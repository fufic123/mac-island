// ISLAND OPEN/CLOSE ANIMATION REGRESSION SUITE.
//
// Guards against island open/close animation regressions. Closing has broken again and again:
// the panel's footer (the limits' coloured bars) jumped up under the notch (945cc8f), the
// panel's coloured edge stayed at the collapsed island's size outside the shrinking body
// (589239d, a6a9a17 for Liquid Glass), panel text showed over the menu bar beside the notch and
// faded too slowly (a16b206), the rim drew NaN paths before layout (ce7ce33), Liquid Glass popped
// in instead of growing out of the notch and its blur showed as a grey band under it (50a0257,
// 577ad95), the expand/collapse dropped frames (f6c239b), the collapsed island hung below the
// menu bar on screens without a notch (8b606b5), and a page turn collapsed the island (e412bdb).
//
// The sizes, radii, opacities and timings are pure functions in IslandCore (IslandLayout,
// IslandFrames, IslandMotion, IslandRimPath) that the view only applies; they are checked here
// for both designs (Crystal, Liquid Glass), on notched and notchless screens, in every mode and
// along every transition (closed→peek, peek→panel, panel→closed, peek→closed, hover open and
// close). Only the wiring that can't leave SwiftUI is checked in the view's source.
//
// If one of these fails, the island animates wrongly again: fix the code, not the check. A
// deliberate change of behaviour needs the user's agreement first.
import CoreGraphics
import Foundation
import IslandCore

/// A source file of the app, read to check how the views are put together.
private func appSource(_ path: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

private func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func lerp(_ a: CGSize, _ b: CGSize, _ t: CGFloat) -> CGSize {
    CGSize(width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
}
private func fits(_ inner: CGSize, in outer: CGSize) -> Bool {
    inner.width <= outer.width + 0.0001 && inner.height <= outer.height + 0.0001
}

/// One screen and the island's sizes on it.
private struct Screen {
    let name: String
    let notch: CGSize
    let menuBar: CGFloat
}

/// One island state: its sizes in each mode, as the model computes them.
private struct Island {
    let screen: Screen
    let showsBar: Bool
    let tallPeek: Bool
    let bodyHeight: CGFloat
    let footerHeight: CGFloat

    var dotRoom: CGFloat { IslandLayout.compactBadgeDiameter(notchHeight: screen.notch.height) + 6 }
    var compact: CGSize { IslandLayout.compactSize(notch: screen.notch, showsBar: showsBar, dotRoom: dotRoom) }
    var peek: CGSize { IslandLayout.peekSize(notchHeight: screen.notch.height, tall: tallPeek) }
    var panel: CGSize { IslandLayout.panelSize(notchHeight: screen.notch.height, bodyHeight: bodyHeight, footerHeight: footerHeight) }

    func frames(_ mode: IslandMode, glass: Bool) -> IslandFrames {
        IslandFrames.make(mode: mode, glass: glass, notch: screen.notch, compact: compact, peek: peek, panel: panel)
    }

    var label: String {
        "\(screen.name), \(showsBar ? "status" : "empty"), \(tallPeek ? "tall" : "short") peek, body \(Int(bodyHeight)) + footer \(Int(footerHeight))"
    }
}

@MainActor
func runCloseAnimationChecks() {
    let line = IslandLayout.rimWidth
    let screens = [
        Screen(name: "14\" notch", notch: CGSize(width: 185, height: 32), menuBar: 37),
        Screen(name: "16\" notch", notch: CGSize(width: 190, height: 38), menuBar: 38),
        Screen(name: "no notch, 24 pt menu bar", notch: CGSize(width: IslandGeometry.fallbackNotchWidth,
                                                               height: IslandGeometry.notchHeight(hasNotch: false, safeAreaTop: 0, menuBarHeight: 24)),
               menuBar: 24),
        Screen(name: "no notch, 22 pt menu bar", notch: CGSize(width: IslandGeometry.fallbackNotchWidth,
                                                               height: IslandGeometry.notchHeight(hasNotch: false, safeAreaTop: 0, menuBarHeight: 22)),
               menuBar: 22),
    ]
    var islands: [Island] = []
    for screen in screens {
        for showsBar in [true, false] {
            for tall in [false, true] {
                // An empty page (min body), a usual one, one with no footer, and one taller than the window.
                for (body, footer): (CGFloat, CGFloat) in [(0, 0), (260, 64), (300, 0), (900, 64)] {
                    islands.append(Island(screen: screen, showsBar: showsBar, tallPeek: tall, bodyHeight: body, footerHeight: footer))
                }
            }
        }
    }
    let designs: [(name: String, glass: Bool)] = [("Crystal", false), ("Liquid Glass", true)]
    let modes = IslandMode.allCases
    // Every change of mode the island makes: hover open/close is closed↔panel, with a peek showing peek↔panel.
    let transitions: [(from: IslandMode, to: IslandMode, name: String)] = [
        (.compact, .peek, "closed→peek"), (.peek, .panel, "peek→panel"), (.panel, .compact, "panel→closed"),
        (.peek, .compact, "peek→closed"), (.compact, .panel, "hover open"), (.panel, .peek, "hover close onto a peek"),
    ]
    let steps: [CGFloat] = stride(from: 0, through: 1, by: 0.05).map { CGFloat($0) } + [1.06, 1.12] // a spring overshoots

    // MARK: Every mode: the edge and the content's mask are the body
    for design in designs {
        var edgeIsBody = true, maskIsBody = true, bodyInIsland = true, edgeOnlyOpen = true, rimNotOpen = true
        var failing: [String] = []
        for island in islands {
            for mode in modes {
                let f = island.frames(mode, glass: design.glass)
                if f.edge != f.body || f.edgeRadius != f.bodyRadius { edgeIsBody = false; failing.append("edge \(mode) \(island.label)") }
                if f.contentMask != f.body || f.contentMaskRadius != f.bodyRadius { maskIsBody = false; failing.append("mask \(mode) \(island.label)") }
                if !fits(f.body, in: f.island) { bodyInIsland = false; failing.append("body \(mode) \(island.label)") }
                if f.edgeOpacity != (mode == .panel ? 1 : 0) { edgeOnlyOpen = false }
                if f.rimOpacity != (mode == .panel ? 0 : 1) { rimNotOpen = false }
            }
        }
        check(edgeIsBody, "\(design.name): the panel's coloured edge has the black body's size and radius in every mode, so it shrinks into the notch with it\(failing.isEmpty ? "" : " \(failing.prefix(2))")")
        check(maskIsBody, "\(design.name): peek and panel content is masked by the black body in every mode, never the collapsed island")
        check(bodyInIsland, "\(design.name): the body never exceeds the island's frame")
        check(edgeOnlyOpen && rimNotOpen, "\(design.name): the panel shows its edge, the collapsed island and a peek show the rim instead")
    }

    // MARK: Every transition, every frame: nothing outside the body
    // The view animates every frame with one curve, so a frame at progress t is the two modes'
    // values interpolated at the same t (a spring past 1 included).
    for design in designs {
        for transition in transitions {
            var ok = true
            var maskInBody = true
            for island in islands {
                let a = island.frames(transition.from, glass: design.glass)
                let b = island.frames(transition.to, glass: design.glass)
                for t in steps {
                    let body = lerp(a.body, b.body, t), bodyRadius = lerp(a.bodyRadius, b.bodyRadius, t)
                    if lerp(a.edge, b.edge, t) != body || lerp(a.edgeRadius, b.edgeRadius, t) != bodyRadius { ok = false }
                    if !fits(lerp(a.contentMask, b.contentMask, t), in: body) { maskInBody = false }
                }
            }
            check(ok, "\(design.name), \(transition.name): the edge traces the body on every frame")
            check(maskInBody, "\(design.name), \(transition.name): the content's mask never exceeds the body on any frame")
        }
    }

    // MARK: Collapsed: only the notch is black, the rim traces it
    do {
        var bodyIsNotch = true, rimTracesNotch = true, openRimIsEdge = true
        for design in designs {
            for island in islands {
                let c = island.frames(.compact, glass: design.glass)
                if c.body != island.screen.notch || c.bodyRadius != IslandLayout.notchCornerRadius { bodyIsNotch = false }
                if !c.rimTracesNotch || c.rim != CGSize(width: island.screen.notch.width + line * 2, height: island.screen.notch.height + line)
                    || c.rimRadius != IslandLayout.notchCornerRadius + line { rimTracesNotch = false }
                for mode in [IslandMode.peek, .panel] {
                    let f = island.frames(mode, glass: design.glass)
                    if f.rimTracesNotch || f.rim != f.island || f.rimRadius != f.islandRadius || f.body != f.island { openRimIsEdge = false }
                }
            }
        }
        check(bodyIsNotch, "collapsed, the black body is only the notch (8 pt corners); the status beside it floats over the menu bar")
        check(rimTracesNotch, "collapsed, the rim traces the notch, one line wider and lower")
        check(openRimIsEdge, "in a peek or the panel the body and the rim are the island's own edge, so the rim morphs from the notch to it")
    }

    // MARK: Liquid Glass: grows out of the notch, plain black collapsed
    do {
        var glassAlways = true, crystalNever = true, blurHidden = true, halo = true, shadow = true
        for island in islands {
            for mode in modes {
                let g = island.frames(mode, glass: true), c = island.frames(mode, glass: false)
                if !g.glassBody { glassAlways = false }
                if c.glassBody { crystalNever = false }
                if g.glassAnimates != (mode != .compact) || c.glassAnimates != (mode != .compact) { blurHidden = false }
                if g.haloOutsideOnly != (mode != .compact) || c.haloOutsideOnly { halo = false }
                let opacity: Double = mode == .compact ? 0 : 0.55
                if c.shadowOpacity != opacity || g.shadowOpacity != (mode == .compact ? 0 : 0.4) { shadow = false }
                if c.shadowRadius != (mode == .panel ? 25 : 20) || c.shadowY != (mode == .panel ? 22 : 16)
                    || g.shadowRadius != c.shadowRadius || g.shadowY != c.shadowY { shadow = false }
            }
        }
        check(glassAlways && crystalNever, "Liquid Glass keeps its glass body in every mode, so it grows out of the notch instead of popping in")
        check(blurHidden, "collapsed, the glass's blur and colour are hidden, so the notch stays plain black (no grey band)")
        check(halo, "the rim's dark halo is kept outside the glass only while it traces the island's edge")
        check(shadow, "no shadow collapsed; the panel's shadow is larger; Crystal 0.55, Liquid Glass 0.4")
    }

    // MARK: Closing: content keeps its own size, the footer stays at the panel's bottom
    do {
        var keeps = true, footerFixed = true, footerHidden = true
        for island in islands {
            for to in [IslandMode.compact, .peek] {
                // The outgoing panel is laid out at the panel's size whatever the island animates to.
                if IslandFrames.contentLayout(for: .panel, peek: island.peek, panel: island.panel) != island.panel { keeps = false }
                let footerTop = IslandLayout.footerTop(panel: island.panel, footerHeight: island.footerHeight)
                if footerTop + island.footerHeight != island.panel.height { footerFixed = false }
                // At the end of the close, the footer is below the body: masked away, not squeezed under the notch.
                if to == .compact, island.footerHeight > 0, footerTop < island.frames(.compact, glass: false).body.height { footerHidden = false }
            }
            if IslandFrames.contentLayout(for: .peek, peek: island.peek, panel: island.panel) != island.peek { keeps = false }
            if IslandFrames.contentLayout(for: .compact, peek: island.peek, panel: island.panel) != nil { keeps = false }
        }
        check(keeps, "peek and panel content is laid out at its own mode's size while it fades out, never the next mode's")
        check(footerFixed, "the footer stays at the panel's bottom while the panel fades out")
        check(footerHidden, "by the end of the close the footer is below the notch-sized body, so it is masked, never drawn under the notch")
    }

    // MARK: Timing: content gone before the body reaches the notch; opening unchanged
    do {
        check(IslandMotion.expand == .spring(response: 0.38, dampingFraction: 0.82), "open: spring, response 0.38 s, damping 0.82 (locked)")
        check(IslandMotion.collapse == .easeOut(duration: 0.24), "close: ease-out 0.24 s, no bounce (locked)")
        check(IslandMotion.contentFadeIn == 0.18 && IslandMotion.compactFade == 0.18, "content and the collapsed status fade in over 0.18 s (locked)")
        check(IslandMotion.contentFadeOut == 0.08, "peek and panel content fade out over 0.08 s (locked)")
        check(IslandMotion.expandSettle == 0.55 && IslandMotion.collapseSettle == 0.3, "open and close count as running for 0.55 s and 0.3 s (locked)")
        check(IslandGeometry.expandDelay == 0.12 && HoverSettings.default.expandDelay == 0.12, "hover opens after 0.12 s (locked)")

        check(IslandMotion.curve(from: .compact, to: .panel) == IslandMotion.expand
              && IslandMotion.curve(from: .peek, to: .panel) == IslandMotion.expand
              && IslandMotion.curve(from: .compact, to: .peek) == IslandMotion.expand,
              "hover open, peek→panel and a new peek open with the spring")
        check(IslandMotion.curve(from: .panel, to: .compact) == IslandMotion.collapse
              && IslandMotion.curve(from: .panel, to: .peek) == IslandMotion.collapse,
              "hover close and panel→closed collapse with the ease-out")
        check(IslandMotion.curve(from: .peek, to: .compact) == IslandMotion.expand, "a peek going away morphs with the spring")
        check(IslandMotion.openClose(expanding: true) == IslandMotion.expand && IslandMotion.openClose(expanding: false) == IslandMotion.collapse,
              "the open/close curve follows isExpanded")

        for transition in transitions {
            let curve = IslandMotion.curve(from: transition.from, to: transition.to)
            let settle = curve.settleTime()
            if transition.from != .compact {
                // The outgoing content fades out in at most half the body's morph.
                check(IslandMotion.contentFadeOut <= settle / 2,
                      "\(transition.name): the content's fade-out (\(IslandMotion.contentFadeOut) s) ends before half the body's morph (\(String(format: "%.2f", settle)) s)")
            }
            check(IslandMotion.settle(from: transition.from, to: transition.to) >= settle,
                  "\(transition.name): the app counts the animation as running until it settles (\(IslandMotion.settle(from: transition.from, to: transition.to)) ≥ \(String(format: "%.2f", settle)) s)")
            if transition.to != .compact {
                check(IslandMotion.contentFadeIn < settle, "\(transition.name): the incoming content has faded in before the body settles")
            }
        }
        check(IslandMotion.expandSettle != IslandMotion.collapseSettle, "open and close are told apart by their duration (the frame monitor's label)")
        check(abs(IslandMotion.Curve.easeOut(duration: 0.24).settleTime() - 0.24) < 0.0001
              && IslandMotion.expand.settleTime() > 0.3 && IslandMotion.expand.settleTime() < 0.4,
              "settle times: an ease-out's duration; the open spring about 0.34 s")
    }

    // MARK: Sizes: inside the menu bar, inside the window, held over a page turn
    do {
        for screen in screens where screen.name.hasPrefix("no notch") {
            let compact = Island(screen: screen, showsBar: true, tallPeek: false, bodyHeight: 0, footerHeight: 0).compact
            check(compact.height == screen.menuBar, "\(screen.name): the collapsed island fills the menu bar and doesn't hang below it")
        }
        var inWindow = true
        let window = IslandLayout.windowSize
        for island in islands {
            for mode in modes {
                let f = island.frames(mode, glass: false)
                if f.island.width + IslandLayout.shadowPadding * 2 > window.width || f.island.height + IslandLayout.shadowPadding > window.height { inWindow = false }
            }
        }
        check(inWindow, "every mode fits the window with room for its shadow")
        check(IslandLayout.panelSize(notchHeight: 32, bodyHeight: 120, heldBodyHeight: 300, footerHeight: 40).height == 32 + 300 + 40
              && IslandLayout.panelSize(notchHeight: 32, bodyHeight: 120, footerHeight: 40).height == 32 + 120 + 40,
              "after a page turn the panel keeps the taller page's height, so it never shrinks out from under the cursor")
        check(IslandLayout.panelSize(notchHeight: 32, bodyHeight: 0, footerHeight: 0).height == 32 + IslandLayout.panelMinBodyHeight
              && IslandLayout.panelSize(notchHeight: 32, bodyHeight: 2000, footerHeight: 64).height == IslandLayout.panelMaxHeight,
              "the panel is never shorter than its minimum body nor taller than 620 pt")
        check(IslandLayout.radius(.compact) == 14 && IslandLayout.radius(.peek) == 26 && IslandLayout.radius(.panel) == 34
              && IslandLayout.notchCornerRadius == 8 && IslandLayout.peekWidth == 400 && IslandLayout.panelWidth == 440,
              "corner radii 14/26/34 (notch 8), widths 400/440 (locked)")
    }

    // MARK: The rim's path: never NaN, before layout or mid-morph
    do {
        check(IslandRimPath.make(in: .zero, radius: 10, inset: 1) == nil && IslandRimPath.make(in: .null, radius: 10, inset: 1) == nil
              && IslandRimPath.make(in: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 30), radius: 10, inset: 1) == nil
              && IslandRimPath.make(in: CGRect(x: 0, y: 0, width: 2, height: 30), radius: 10, inset: 1) == nil,
              "a rim not laid out yet (zero, null, infinite or too narrow) draws nothing instead of NaN points")
        var finite = true
        for island in islands {
            for transition in transitions {
                let a = island.frames(transition.from, glass: false), b = island.frames(transition.to, glass: false)
                for t in steps {
                    let size = lerp(a.rim, b.rim, t)
                    for inset in [0, line / 2] {
                        guard let p = IslandRimPath.make(in: CGRect(origin: .zero, size: size), radius: lerp(a.rimRadius, b.rimRadius, t), inset: inset) else {
                            finite = false; continue
                        }
                        let values = [p.sides.minX, p.sides.maxX, p.sides.minY, p.bottom, p.cornerRadius]
                        if values.contains(where: { !$0.isFinite }) || p.cornerRadius < 0 || p.cornerRadius > p.sides.width / 2
                            || p.bottom - p.cornerRadius < p.sides.minY - 0.0001 { finite = false }
                    }
                }
            }
        }
        check(finite, "every frame of every morph draws a finite rim whose corners fit it")
    }

    // MARK: The view's wiring (SwiftUI only; the values above are what it applies)
    do {
        let island = appSource("Sources/MacIsland/UI/Island/IslandView.swift")
        let model = appSource("Sources/MacIsland/State/IslandModel.swift")
        let crystal = appSource("Sources/MacIsland/UI/DesignSystem/Crystal.swift")
        let theme = appSource("Sources/MacIsland/UI/DesignSystem/Theme.swift")
        let rim = appSource("Sources/MacIsland/UI/DesignSystem/Rim.swift")
        check(!island.isEmpty && !model.isEmpty && !crystal.isEmpty && !theme.isEmpty && !rim.isEmpty, "the island's sources are readable from the checks")

        check(occurrences("model.frames(glass: Theme.isGlass)", in: island) == 1 && !island.contains("model.currentSize")
              && !island.contains("model.currentRadius") && !island.contains("bodySize"),
              "the island view takes every size and radius from IslandFrames, none of its own")
        let expanded = island.components(separatedBy: "expandedContent\n").dropFirst().first?
            .components(separatedBy: "border(frames)").first ?? ""
        check(expanded.contains(".mask(alignment: .top)") && expanded.contains("frames.contentMaskRadius")
              && expanded.contains(".frame(width: frames.contentMask.width, height: frames.contentMask.height)")
              && !expanded.contains(".clipShape(shape)"),
              "peek and panel content is masked by the body's frame (contentMask), not clipped to the island")
        let edge = island.components(separatedBy: "// The panel's edge traces the black body").dropFirst().first ?? ""
        check(edge.contains("GlassRim(gem: model.stateGem, radius: frames.edgeRadius") && edge.contains("LitBorder(gem: model.stateGem, radius: frames.edgeRadius)")
              && edge.contains(".frame(width: frames.edge.width, height: frames.edge.height)") && edge.contains(".opacity(frames.edgeOpacity)"),
              "both designs' panel edge is drawn at the edge frame (the body's)")
        // a6a9a17: removed on close, the glass edge lingered at the panel's size while it faded.
        let glassEdge = edge.components(separatedBy: "GlassRim(").first ?? ""
        check(!glassEdge.contains("if model.mode"), "the Liquid Glass edge is always there and fades by opacity, never removed on close")
        check(island.contains(".frame(width: bodyWidth, height: bodyHeight)") && island.contains("let bodyWidth = frames.body.width"),
              "the black body (and the glass) are drawn at the body frame")

        let expandedBody = island.components(separatedBy: "private var expandedContent").dropFirst().first?
            .components(separatedBy: "/// One rim").first ?? ""
        let peekCase = expandedBody.components(separatedBy: "case .peek:").dropFirst().first?.components(separatedBy: "case .panel:").first ?? ""
        let panelCase = expandedBody.components(separatedBy: "case .panel:").dropFirst().first ?? ""
        check(panelCase.contains("IslandFrames.contentLayout(for: .panel") && panelCase.contains(".frame(width: layout.width, height: layout.height, alignment: .top)"),
              "the panel is framed at its own size, so its footer never jumps under the notch on close")
        check(peekCase.contains("IslandFrames.contentLayout(for: .peek") && peekCase.contains(".frame(width: layout.width, height: layout.height, alignment: .top)"),
              "a peek is framed at its own size, so its glyph and line don't jump while it fades out")
        check(occurrences(".transition(Self.closeFade)", in: expandedBody) == 2
              && island.contains("removal: AnyTransition.opacity.animation(.easeOut(duration: IslandMotion.contentFadeOut))")
              && island.contains("insertion: AnyTransition.opacity.animation(.easeOut(duration: IslandMotion.contentFadeIn))"),
              "peek and panel content use the close fade built from IslandMotion")
        // f6c239b: content laid out once at its final size, revealed by the animating silhouette.
        check(occurrences(".transaction { $0.animation = nil }", in: island) == 2 && island.contains(".drawingGroup()"),
              "content isn't re-laid-out on every frame, and the resizing shadow is rasterized on the GPU")
        check(model.contains("@ObservationIgnored var rowFrames"), "row frames aren't observed, so the morph doesn't re-render the island every frame")
        check(island.contains(".animation(Animation(IslandMotion.openClose(expanding: model.isExpanded)), value: model.isExpanded)")
              && island.contains(".animation(Crystal.expand, value: model.peek)"),
              "the island animates open/close with IslandMotion.openClose and a peek with the spring")
        check(crystal.contains("static let expand = Animation(IslandMotion.expand)") && crystal.contains("static let collapse = Animation(IslandMotion.collapse)"),
              "Crystal's expand and collapse are IslandMotion's curves")
        check(model.contains("static let expandDuration: TimeInterval = IslandMotion.expandSettle")
              && model.contains("static let collapseDuration: TimeInterval = IslandMotion.collapseSettle")
              && model.contains("noteTransition(isExpanded ? Self.expandDuration : Self.collapseDuration)"),
              "the model counts open and close as running for IslandMotion's settle times")
        check(model.contains("IslandFrames.make(mode: mode, glass: glass, notch: notchSize, compact: compactSize, peek: peekSize, panel: panelSize)")
              && model.contains("IslandLayout.panelSize(") && model.contains("IslandLayout.peekSize(") && model.contains("IslandLayout.compactSize("),
              "the model's sizes are IslandLayout's")
        // 50a0257 / 577ad95: the glass body's notch cap is an overlay (a taller body pushed the blur
        // out under the notch), and the glass never takes clicks.
        let glassBody = theme.components(separatedBy: "struct GlassBody: View").dropFirst().first?.components(separatedBy: "struct GlassRim").first ?? ""
        check(glassBody.contains("Color.clear.overlay(alignment: .top)") && glassBody.contains(".opacity(animates ? 1 : 0)"),
              "Liquid Glass: the black notch cap is an overlay and the blur is hidden collapsed, so no grey band under the notch")
        check(occurrences(".allowsHitTesting(false)", in: glassBody) >= 2
              && (theme.components(separatedBy: "struct GlassRim: View").dropFirst().first?.contains(".allowsHitTesting(false)") ?? false),
              "Liquid Glass's body and edge never take the panel's clicks")
        check(rim.contains("guard let rim = IslandRimPath.make(in: rect, radius: radius, inset: inset) else { return Path() }"),
              "the rim shape draws IslandRimPath, which refuses a frame not laid out yet")
    }
}
