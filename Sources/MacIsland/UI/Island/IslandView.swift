import SwiftUI
import IslandCore

struct IslandView: View {
    let model: IslandModel
    let onFocus: (AgentSession) -> Void
    let onDecide: (_ sessionId: String, _ requestId: UUID, _ decision: PermissionDecision) -> Void
    let onReply: (_ sessionId: String, _ text: String) -> Void
    let onOnboarding: (OnboardingAction) -> Void

    var body: some View {
        let size = model.currentSize
        let radius = model.currentRadius
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
        let shadowPad = IslandModel.shadowPadding
        ZStack(alignment: .top) {
            // Blurring a resizing shadow every frame is the heaviest part of the morph;
            // rasterize it on the GPU (padded so the blur isn't clipped).
            // In compact the black is only the notch, so the circles beside it float over the menu bar;
            // it grows into the island when it opens.
            let bodyRadius = self.bodyRadius
            let bodyShape = UnevenRoundedRectangle(bottomLeadingRadius: bodyRadius, bottomTrailingRadius: bodyRadius,
                                                   style: .continuous)
            let bodyWidth = bodySize.width
            let bodyHeight = bodySize.height
            // The glass stays through every mode so it grows out of the notch instead of popping in;
            // collapsed it shows only black.
            let glassBody = Theme.isGlass
            let shadowOpacity = model.mode == .compact ? 0 : (Theme.isGlass ? 0.4 : 0.55)
            ZStack {
                bodyShape
                    .fill(.black)
                    .shadow(color: .black.opacity(shadowOpacity), radius: model.mode == .panel ? 25 : 20, y: model.mode == .panel ? 22 : 16)
                if glassBody {
                    // Glass is see-through: keep only the shadow outside it.
                    bodyShape.fill(.black).blendMode(.destinationOut)
                }
            }
                .frame(width: bodyWidth, height: bodyHeight)
                .padding(shadowPad)
                .drawingGroup()
                .padding(-shadowPad)
            if glassBody {
                GlassBody(radius: bodyRadius, notchHeight: model.notchHeight, gem: model.mode == .peek ? (model.peek?.gem ?? model.stateGem) : model.stateGem,
                          animates: model.mode != .compact)
                    .frame(width: bodyWidth, height: bodyHeight)
            }
            // Content is laid out once at its final size and only revealed by the animating
            // silhouette, instead of being re-laid-out (scroll view and all) on every frame.
            compactContent
                .frame(width: size.width, height: size.height, alignment: .top)
                .transaction { $0.animation = nil }
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
            // Peek and panel text is masked by the black body itself: clipped to the collapsed
            // island (wider than the notch) instead, it showed over the menu bar beside the notch
            // while the body shrank into it on close.
            expandedContent
                .frame(width: size.width, height: size.height, alignment: .top)
                .transaction { $0.animation = nil }
                .frame(width: size.width, height: size.height, alignment: .top)
                .mask(alignment: .top) { bodyShape.frame(width: bodyWidth, height: bodyHeight) }
            border(radius: radius)
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: IslandModel.coordinateSpace)
        .onPreferenceChange(RowFramesKey.self) { frames in
            MainActor.assumeIsolated { model.rowFrames = frames }
        }
        .onPreferenceChange(CursorRegionsKey.self) { regions in
            MainActor.assumeIsolated { model.cursorRegions = regions }
        }
        .onPreferenceChange(ScrollFrameKey.self) { frame in
            MainActor.assumeIsolated { model.scrollFrame = frame }
        }
        .onPreferenceChange(PanelBodyHeightKey.self) { height in
            MainActor.assumeIsolated { model.panelBodyHeight = height }
        }
        .onPreferenceChange(PanelFooterHeightKey.self) { height in
            MainActor.assumeIsolated { if model.panelFooterHeight != height { model.panelFooterHeight = height } }
        }
        .animation(model.isExpanded ? Crystal.expand : Crystal.collapse, value: model.isExpanded)
        .animation(Crystal.expand, value: model.peek)
        .animation(Crystal.expand, value: model.panelBodyHeight)
        .animation(Crystal.expand, value: model.panelFooterHeight)
        .animation(Crystal.expand, value: model.showsBar)
        .foregroundStyle(Crystal.text)
        // Rebuild everything when the design changes, so every token is read afresh.
        .id(model.prefs.design)
    }

    /// The black body: the island's own size, except collapsed, where it is only the notch (the
    /// circles beside it float over the menu bar).
    private var bodySize: CGSize {
        model.mode == .compact ? CGSize(width: model.notchWidth, height: model.notchHeight) : model.currentSize
    }

    private var bodyRadius: CGFloat {
        model.mode == .compact ? IslandModel.notchCornerRadius : model.currentRadius
    }

    /// Carries its own animation, since the content's layout transaction is not animated.
    private static let fade = AnyTransition.opacity.animation(.easeOut(duration: 0.18))
    /// Peek and panel content fades in as before but is gone well before the body reaches the
    /// notch on close (`Crystal.collapse`), so no text lingers.
    private static let closeFade = AnyTransition.asymmetric(
        insertion: AnyTransition.opacity.animation(.easeOut(duration: 0.18)),
        removal: AnyTransition.opacity.animation(.easeOut(duration: 0.08)))

    @ViewBuilder
    private var compactContent: some View {
        if model.mode == .compact, model.showsBar {
            CompactContent(model: model)
                .transition(Self.fade)
        }
    }

    @ViewBuilder
    private var expandedContent: some View {
        switch model.mode {
        case .compact:
            EmptyView()
        case .peek:
            if let peek = model.peek {
                PeekContent(peek: peek, headerHeight: model.notchHeight, notchWidth: model.notchWidth)
                    .transition(Self.closeFade)
            }
        case .panel:
            // At the panel's own size, which it keeps while it fades out on close. Laid out at
            // the collapsed island's size instead, the footer (the limits' coloured bars) jumped
            // up under the notch and lingered there after the island's edge had shrunk past it.
            PanelContent(model: model, onFocus: onFocus, onDecide: onDecide, onReply: onReply,
                         onOnboarding: onOnboarding)
                .frame(width: model.panelSize.width, height: model.panelSize.height, alignment: .top)
                .transition(Self.closeFade)
        }
    }

    /// One rim for every mode, so it morphs between tracing the notch (compact) and the island's
    /// edge (peek, panel) instead of jumping. The open panel shows its steady border over it.
    @ViewBuilder
    private func border(radius: CGFloat) -> some View {
        let gem: Gem? = switch model.mode {
        case .compact: model.showsBar ? model.stateGem : nil
        case .peek: model.peek?.gem
        case .panel: model.stateGem
        }
        let line = IslandModel.notchRimWidth
        let tracesNotch = model.mode == .compact
        let rimSize = tracesNotch
            ? CGSize(width: model.notchWidth + line * 2, height: model.notchHeight + line)
            : model.currentSize
        ZStack(alignment: .top) {
            if let gem {
                let rimRadius = tracesNotch ? IslandModel.notchCornerRadius + line : radius
                // Faint black halo under the line, so it stands out against any menu bar.
                IslandRimShape(radius: rimRadius, inset: line / 2)
                    .stroke(.black.opacity(0.55), lineWidth: line * 3.5)
                    .blur(radius: 2)
                    // Glass: only outside, since inside it would draw a dark ring on the glass.
                    .mask(OutsideMask(radius: rimRadius, inverted: Theme.isGlass && !tracesNotch).fill(style: FillStyle(eoFill: true)))
                    .frame(width: rimSize.width, height: rimSize.height)
                    .opacity(model.mode == .panel ? 0 : 1)
                    .transition(.opacity)
                Group {
                    if Theme.isGlass {
                        LiquidRim(gem: gem, radius: rimRadius)
                    } else {
                        Rim(gem: gem, radius: rimRadius)
                    }
                }
                    .frame(width: rimSize.width, height: rimSize.height)
                    .opacity(model.mode == .panel ? 0 : 1)
                    .transition(.opacity)
            }
            // The panel's edge traces the black body, so on close it shrinks into the notch with it.
            // Sized to the collapsed island instead (wider than the notch, with the circles beside
            // it), the coloured line stayed outside the shrinking body while it faded, and lingered.
            Group {
                if Theme.isGlass {
                    // Always there, like Crystal's border: removed on close, it lingered at the panel's
                    // size while it faded out.
                    GlassRim(gem: model.stateGem, radius: bodyRadius, animates: model.mode == .panel)
                } else {
                    LitBorder(gem: model.stateGem, radius: bodyRadius)
                }
            }
                .frame(width: bodySize.width, height: bodySize.height)
                .opacity(model.mode == .panel ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Everything around the island (and under it unless `inverted` is false, which masks nothing).
private struct OutsideMask: Shape {
    var radius: CGFloat
    var inverted: Bool

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path(rect.insetBy(dx: -40, dy: -40))
        if inverted {
            p.addPath(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
                .path(in: rect.insetBy(dx: 0, dy: -1).offsetBy(dx: 0, dy: -1)))
        }
        return p
    }
}
