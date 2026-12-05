import CoreGraphics

/// What the island shows: the notch with its status beside it, a peek's one-line announcement,
/// or the open panel.
public enum IslandMode: Sendable, Equatable, CaseIterable {
    case compact, peek, panel
}

/// The island's sizes and corner radii in each mode, and every frame the view draws for a mode.
/// Pure, so the open and close animation's geometry can be checked; the view only applies it.
/// SwiftUI animates each frame from one mode's value to the next with the same curve, so frames
/// that are equal in every mode (the body, the panel's edge, the content's mask) stay equal on
/// every frame in between.
public enum IslandLayout {
    /// The collapsed island's width with its status beside the notch (at least the notch plus room).
    public static let compactWidth: CGFloat = 300
    /// Room beside the notch for the collapsed island's glyph and count badges.
    public static let compactNotchRoom: CGFloat = 88
    public static let compactRadius: CGFloat = 14
    /// Bottom corner radius of the MacBook's hardware notch.
    public static let notchCornerRadius: CGFloat = 8
    /// The compact rim's width; the collapsed island extends this far below the notch so the line shows.
    public static let rimWidth: CGFloat = IslandGeometry.rimWidth
    public static let peekWidth: CGFloat = 400
    public static let peekRowHeight: CGFloat = 38
    public static let tallPeekBodyHeight: CGFloat = 60
    public static let peekRadius: CGFloat = 26
    public static let panelWidth: CGFloat = 440
    public static let panelMaxHeight: CGFloat = 620
    /// The open panel's body is never shorter than this, so an empty page still has room.
    public static let panelMinBodyHeight: CGFloat = 40
    public static let panelRadius: CGFloat = 34
    /// Room around the island inside the window for its shadow.
    public static let shadowPadding: CGFloat = 60

    /// The collapsed island without its outer dots: the glyph and count badges sit at its edges.
    public static func compactBaseWidth(notchWidth: CGFloat) -> CGFloat {
        max(compactWidth, notchWidth + compactNotchRoom)
    }

    /// Diameter of the collapsed island's round badges and dots.
    public static func compactBadgeDiameter(notchHeight: CGFloat) -> CGFloat {
        min(24, notchHeight + rimWidth - 8)
    }

    /// The collapsed island: beside the notch when it shows a status (plus the outer dots' room on
    /// each side), otherwise hidden inside the notch.
    public static func compactSize(notch: CGSize, showsBar: Bool, dotRoom: CGFloat) -> CGSize {
        showsBar
            ? CGSize(width: compactBaseWidth(notchWidth: notch.width) + dotRoom * 2, height: notch.height + rimWidth)
            : notch
    }

    public static func peekSize(notchHeight: CGFloat, tall: Bool) -> CGSize {
        let body = tall ? tallPeekBodyHeight : peekRowHeight + 4
        return CGSize(width: peekWidth, height: notchHeight + body)
    }

    /// The open panel: the header beside the notch, the page's body (or the taller height held
    /// over a page turn), and the shared footer, never taller than the window allows.
    public static func panelSize(notchHeight: CGFloat, bodyHeight: CGFloat, heldBodyHeight: CGFloat = 0,
                                 footerHeight: CGFloat) -> CGSize {
        let height = notchHeight + max(bodyHeight, heldBodyHeight, panelMinBodyHeight) + footerHeight
        return CGSize(width: panelWidth, height: min(height, panelMaxHeight))
    }

    public static func radius(_ mode: IslandMode) -> CGFloat {
        switch mode {
        case .compact: compactRadius
        case .peek: peekRadius
        case .panel: panelRadius
        }
    }

    /// The window: the largest island plus its shadow.
    public static var windowSize: CGSize {
        CGSize(width: panelWidth + shadowPadding * 2, height: panelMaxHeight + shadowPadding)
    }

    /// Where the panel's footer starts, from the panel's top. The panel is laid out at its own
    /// size (see `IslandFrames.panelContent`), so this holds while it fades out on close.
    public static func footerTop(panel: CGSize, footerHeight: CGFloat) -> CGFloat {
        panel.height - footerHeight
    }
}

/// Every frame the island's view draws in one mode, all hanging from the top edge, centred.
public struct IslandFrames: Equatable, Sendable {
    /// The island's frame: the window's content, and the collapsed status's clip.
    public var island: CGSize
    public var islandRadius: CGFloat
    /// The black body (and Liquid Glass's glass): the island, except collapsed, where it is only
    /// the notch and the status beside it floats over the menu bar.
    public var body: CGSize
    public var bodyRadius: CGFloat
    /// The open panel's coloured edge (Crystal's LitBorder, Liquid Glass's GlassRim). It traces
    /// the body, so on close it shrinks into the notch with it.
    public var edge: CGSize
    public var edgeRadius: CGFloat
    public var edgeOpacity: Double
    /// The peek's and panel's content is masked by this: the body, so no text shows outside it.
    public var contentMask: CGSize
    public var contentMaskRadius: CGFloat
    /// The rim of the collapsed island and a peek: it traces the notch collapsed and the
    /// island's edge in a peek, and morphs between them. The panel shows its edge instead.
    public var rim: CGSize
    public var rimRadius: CGFloat
    public var rimOpacity: Double
    public var rimTracesNotch: Bool
    /// The rim's dark halo is masked to the outside of the island only in Liquid Glass while it
    /// traces the island's edge (inside it would draw a dark ring on the glass).
    public var haloOutsideOnly: Bool
    /// Liquid Glass's glass is there in every mode, so it grows out of the notch; collapsed its
    /// blur and liquid colour are hidden, so the notch stays plain black.
    public var glassBody: Bool
    public var glassAnimates: Bool
    public var shadowOpacity: Double
    public var shadowRadius: CGFloat
    public var shadowY: CGFloat

    /// The frames for `mode`, given the notch and the island's size in each mode.
    public static func make(mode: IslandMode, glass: Bool, notch: CGSize,
                            compact: CGSize, peek: CGSize, panel: CGSize) -> IslandFrames {
        let island: CGSize = switch mode {
        case .compact: compact
        case .peek: peek
        case .panel: panel
        }
        let islandRadius = IslandLayout.radius(mode)
        let collapsed = mode == .compact
        let body = collapsed ? notch : island
        let bodyRadius = collapsed ? IslandLayout.notchCornerRadius : islandRadius
        let line = IslandLayout.rimWidth
        let rim = collapsed ? CGSize(width: notch.width + line * 2, height: notch.height + line) : island
        let rimRadius = collapsed ? IslandLayout.notchCornerRadius + line : islandRadius
        return IslandFrames(
            island: island, islandRadius: islandRadius,
            body: body, bodyRadius: bodyRadius,
            edge: body, edgeRadius: bodyRadius, edgeOpacity: mode == .panel ? 1 : 0,
            contentMask: body, contentMaskRadius: bodyRadius,
            rim: rim, rimRadius: rimRadius, rimOpacity: mode == .panel ? 0 : 1, rimTracesNotch: collapsed,
            haloOutsideOnly: glass && !collapsed,
            glassBody: glass, glassAnimates: !collapsed,
            shadowOpacity: collapsed ? 0 : (glass ? 0.4 : 0.55),
            shadowRadius: mode == .panel ? 25 : 20,
            shadowY: mode == .panel ? 22 : 16)
    }

    /// The size the peek's or panel's content is laid out at: its own mode's size, which it keeps
    /// while it fades out, whatever the island animates to. Laid out at the island's new size
    /// instead, the panel's footer jumped up under the notch on close.
    public static func contentLayout(for mode: IslandMode, peek: CGSize, panel: CGSize) -> CGSize? {
        switch mode {
        case .compact: nil
        case .peek: peek
        case .panel: panel
        }
    }
}

/// The open and close animations' curves and timings. The app builds its SwiftUI animations
/// from these; the checks lock them and their order.
public enum IslandMotion {
    /// An animation curve, as SwiftUI's spring or ease-out.
    public enum Curve: Equatable, Sendable {
        case spring(response: Double, dampingFraction: Double)
        case easeOut(duration: Double)

        /// About when the island stops visibly moving: an ease-out's duration, or the time a
        /// spring's oscillation decays to `tolerance` of the distance.
        public func settleTime(tolerance: Double = 0.01) -> Double {
            switch self {
            case let .easeOut(duration): duration
            case let .spring(response, damping):
                // SwiftUI's spring: angular frequency 2π/response, decay damping × that.
                log(1 / tolerance) / (damping * 2 * .pi / response)
            }
        }
    }

    /// Opening, a peek and any resize: a spring with a little bounce.
    public static let expand = Curve.spring(response: 0.38, dampingFraction: 0.82)
    /// Closing: faster and bounce-free.
    public static let collapse = Curve.easeOut(duration: 0.24)
    /// The collapsed status fading in and out.
    public static let compactFade: Double = 0.18
    /// Peek and panel content fading in.
    public static let contentFadeIn: Double = 0.18
    /// Peek and panel content fading out: well before the body reaches the notch, so no text lingers.
    public static let contentFadeOut: Double = 0.08
    /// How long the app treats an open (or peek) and a close as running: the frame monitor
    /// watches them, and background results wait until then.
    public static let expandSettle: Double = 0.55
    public static let collapseSettle: Double = 0.3

    /// The curve the island morphs with when the panel opens or closes.
    public static func openClose(expanding: Bool) -> Curve { expanding ? expand : collapse }

    /// The curve for a change of mode: opening or closing the panel uses `openClose`; a peek
    /// appearing or going away (the panel untouched) uses `expand`.
    public static func curve(from: IslandMode, to: IslandMode) -> Curve {
        if from != to, from == .panel || to == .panel { return openClose(expanding: to == .panel) }
        return expand
    }

    /// How long the app counts a change of mode as running (see `expandSettle`).
    public static func settle(from: IslandMode, to: IslandMode) -> Double {
        from == .panel && to != .panel ? collapseSettle : expandSettle
    }
}

/// The rim's path inside its frame: the sides and the bottom with rounded corners, inset by half
/// the line. Nil for a frame too small to draw in (a view not laid out yet is zero-sized, and
/// insetting it gave the null rect, whose infinite origin turned every point into NaN).
public struct IslandRimPath: Equatable, Sendable {
    /// The line's sides, from `rect.minY - inset` (above the top, so it merges into the menu bar).
    public var sides: CGRect
    public var bottom: CGFloat
    public var cornerRadius: CGFloat

    public static func make(in rect: CGRect, radius: CGFloat, inset: CGFloat) -> IslandRimPath? {
        guard rect.width > 2 * inset, rect.height > inset, rect.width.isFinite, rect.height.isFinite else { return nil }
        let r = rect.insetBy(dx: inset, dy: 0)
        let bottom = rect.maxY - inset
        return IslandRimPath(sides: r, bottom: bottom, cornerRadius: max(0, min(radius - inset, r.width / 2, bottom - r.minY)))
    }
}
