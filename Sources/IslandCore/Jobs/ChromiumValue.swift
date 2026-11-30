import Foundation

/// Just enough of Chromium's storage formats to read a value Claude Desktop keeps in IndexedDB:
/// Snappy (raw, unframed) and V8's structured-clone wire format. Values come back as Foundation
/// types, as JSONSerialization gives them: [String: Any], [Any], String, Double, Bool, NSNull.
/// Anything malformed or unknown gives nil, never a crash.
public enum ChromiumValue {
    /// Decodes an IndexedDB value as Chromium writes it to a blob file: Blink's header, optionally
    /// Snappy-compressed (ff 11 02 …), then the V8-serialized value.
    public static func decodeIndexedDBBlob(_ data: Data) -> Any? {
        var bytes = [UInt8](data)
        if bytes.count > 3, bytes[0] == 0xFF, bytes[1] == 0x11, bytes[2] == 0x02 {
            guard let raw = snappyDecompress(bytes[3...]) else { return nil }
            bytes = raw
        }
        // Blink's envelope (ff <version> fe <offsets>) comes first; V8's own header is
        // ff <version> and the top-level value an object ('o').
        let limit = min(bytes.count - 2, 64)
        guard limit > 0 else { return nil }
        for i in 0..<limit where bytes[i] == 0xFF && (0x0D...0x1F).contains(bytes[i + 1]) && bytes[i + 2] == UInt8(ascii: "o") {
            var reader = V8Reader(bytes: bytes, at: i + 2)
            return reader.value()
        }
        return nil
    }

    /// Raw Snappy: a varint length, then literals and back-references.
    public static func snappyDecompress<C: Collection>(_ input: C) -> [UInt8]? where C.Element == UInt8, C.Index == Int {
        var i = input.startIndex
        let end = input.endIndex
        func varint() -> Int? {
            var result = 0, shift = 0
            while i < end, shift < 35 {
                let b = input[i]
                i += 1
                result |= Int(b & 0x7F) << shift
                if b < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        guard let length = varint(), length < 512 << 20 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(length)
        while i < end {
            let tag = input[i]
            i += 1
            switch tag & 3 {
            case 0:
                var len = Int(tag >> 2)
                if len >= 60 {
                    let n = len - 59
                    guard i + n <= end else { return nil }
                    len = 0
                    for k in 0..<n { len |= Int(input[i + k]) << (8 * k) }
                    i += n
                }
                len += 1
                guard i + len <= end else { return nil }
                out.append(contentsOf: input[i..<(i + len)])
                i += len
            default:
                let len: Int, offset: Int
                switch tag & 3 {
                case 1:
                    guard i < end else { return nil }
                    len = Int((tag >> 2) & 7) + 4
                    offset = Int(tag >> 5) << 8 | Int(input[i])
                    i += 1
                case 2:
                    guard i + 2 <= end else { return nil }
                    len = Int(tag >> 2) + 1
                    offset = Int(input[i]) | Int(input[i + 1]) << 8
                    i += 2
                default:
                    guard i + 4 <= end else { return nil }
                    len = Int(tag >> 2) + 1
                    offset = (0..<4).reduce(0) { $0 | Int(input[i + $1]) << (8 * $1) }
                    i += 4
                }
                guard offset > 0, offset <= out.count else { return nil }
                let start = out.count - offset
                for k in 0..<len { out.append(out[start + k]) }
            }
            guard out.count <= length else { return nil }
        }
        return out.count == length ? out : nil
    }
}

/// V8's ValueSerializer format, the subset plain data uses (objects, arrays, strings, numbers,
/// dates, maps, sets, errors). Host objects, buffers and WebAssembly end the read with nil.
struct V8Reader {
    private let bytes: [UInt8]
    private var i: Int
    /// Objects by id, for back-references ('^').
    private var objects: [Any] = []
    private var depth = 0

    init(bytes: [UInt8], at index: Int) {
        self.bytes = bytes
        i = index
    }

    private mutating func byte() -> UInt8? {
        guard i < bytes.count else { return nil }
        defer { i += 1 }
        return bytes[i]
    }

    private mutating func varint() -> UInt64? {
        var result: UInt64 = 0, shift: UInt64 = 0
        while let b = byte() {
            guard shift < 64 else { return nil }
            result |= UInt64(b & 0x7F) << shift
            if b < 0x80 { return result }
            shift += 7
        }
        return nil
    }

    private mutating func double() -> Double? {
        guard i + 8 <= bytes.count else { return nil }
        var bits: UInt64 = 0
        for k in 0..<8 { bits |= UInt64(bytes[i + k]) << (8 * UInt64(k)) }
        i += 8
        return Double(bitPattern: bits)
    }

    private mutating func raw(_ count: UInt64) -> ArraySlice<UInt8>? {
        guard count <= UInt64(bytes.count - i) else { return nil }
        defer { i += Int(count) }
        return bytes[i..<(i + Int(count))]
    }

    /// Reserves an id for an object about to be read, in the order V8 numbers them.
    private mutating func reserve() -> Int {
        objects.append(NSNull())
        return objects.count - 1
    }

    mutating func value() -> Any? {
        depth += 1
        defer { depth -= 1 }
        guard depth < 200 else { return nil }
        var tag: UInt8
        repeat {
            guard let t = byte() else { return nil }
            tag = t
            // Padding, and a version header where one may appear.
            if tag == 0xFF { guard varint() != nil else { return nil } }
        } while tag == 0x00 || tag == 0xFF
        switch Character(Unicode.Scalar(tag)) {
        case "_", "-", "0", "h": return NSNull()
        case "T": return true
        case "F": return false
        case "I":
            guard let v = varint() else { return nil }
            return Double(Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1))))
        case "U":
            return varint().map { Double($0) }
        case "N": return double()
        case "Z":
            // BigInt: a bitfield (byte length << 1 | sign) and its digits; kept as a number.
            guard let bits = varint(), raw(bits >> 1) != nil else { return nil }
            return 0.0
        case "\"":
            guard let n = varint(), let s = raw(n) else { return nil }
            return String(decoding: s.map { UInt16($0) }, as: UTF16.self)
        case "c":
            guard let n = varint(), n % 2 == 0, let s = raw(n) else { return nil }
            let units = stride(from: s.startIndex, to: s.endIndex, by: 2).map { UInt16(s[$0]) | UInt16(s[$0 + 1]) << 8 }
            return String(decoding: units, as: UTF16.self)
        case "S":
            guard let n = varint(), let s = raw(n) else { return nil }
            return String(decoding: s, as: UTF8.self)
        case "^":
            guard let id = varint(), id < objects.count else { return nil }
            return objects[Int(id)]
        case "D":
            let id = reserve()
            guard let ms = double() else { return nil }
            objects[id] = ms
            return ms
        case "y", "x":
            let id = reserve()
            objects[id] = tag == UInt8(ascii: "y")
            return tag == UInt8(ascii: "y")
        case "n":
            let id = reserve()
            guard let v = double() else { return nil }
            objects[id] = v
            return v
        case "z":
            let id = reserve()
            guard let bits = varint(), raw(bits >> 1) != nil else { return nil }
            objects[id] = 0.0
            return 0.0
        case "s":
            let id = reserve()
            guard let s = value() as? String else { return nil }
            objects[id] = s
            return s
        case "R":
            let id = reserve()
            guard let source = value() as? String, varint() != nil else { return nil }
            objects[id] = source
            return source
        case "o":
            let id = reserve()
            var dict: [String: Any] = [:]
            while i < bytes.count, bytes[i] != UInt8(ascii: "{") {
                guard let key = value(), let item = value() else { return nil }
                dict[Self.key(key)] = item
            }
            guard byte() != nil, varint() != nil else { return nil }
            objects[id] = dict
            return dict
        case "A":
            let id = reserve()
            guard let count = varint(), count < 10_000_000 else { return nil }
            var array: [Any] = []
            array.reserveCapacity(Int(min(count, 4096)))
            for _ in 0..<count {
                guard let item = value() else { return nil }
                array.append(item)
            }
            // Extra properties, then '$' with the property count and length.
            while i < bytes.count, bytes[i] != UInt8(ascii: "$") {
                guard value() != nil, value() != nil else { return nil }
            }
            guard byte() != nil, varint() != nil, varint() != nil else { return nil }
            objects[id] = array
            return array
        case "a":
            let id = reserve()
            guard let length = varint(), length < 10_000_000 else { return nil }
            var items: [Int: Any] = [:]
            while i < bytes.count, bytes[i] != UInt8(ascii: "@") {
                guard let key = value(), let item = value() else { return nil }
                if let index = key as? Double, index >= 0, index < Double(length) { items[Int(index)] = item }
            }
            guard byte() != nil, varint() != nil, varint() != nil else { return nil }
            let array: [Any] = (0..<Int(length)).map { items[$0] ?? NSNull() }
            objects[id] = array
            return array
        case ";":
            let id = reserve()
            var dict: [String: Any] = [:]
            while i < bytes.count, bytes[i] != UInt8(ascii: ":") {
                guard let key = value(), let item = value() else { return nil }
                dict[Self.key(key)] = item
            }
            guard byte() != nil, varint() != nil else { return nil }
            objects[id] = dict
            return dict
        case "'":
            let id = reserve()
            var set: [Any] = []
            while i < bytes.count, bytes[i] != UInt8(ascii: ",") {
                guard let item = value() else { return nil }
                set.append(item)
            }
            guard byte() != nil, varint() != nil else { return nil }
            objects[id] = set
            return set
        case "r":
            // An error: prototype tags, then its message, stack and cause, up to '.'.
            let id = reserve()
            var message: Any = NSNull()
            while let sub = byte() {
                switch Character(Unicode.Scalar(sub)) {
                case "E", "R", "S", "U", "T", "C": continue
                case "m": guard let m = value() else { return nil }; message = m
                case "s", "c": guard value() != nil else { return nil }
                case ".":
                    objects[id] = ["message": message]
                    return objects[id]
                default: return nil
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func key(_ key: Any) -> String {
        if let s = key as? String { return s }
        if let d = key as? Double, d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(describing: key)
    }
}
