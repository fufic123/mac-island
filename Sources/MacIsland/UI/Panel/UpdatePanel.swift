import AppKit
import IslandCore
import SwiftUI

/// Shown instead of the sessions while a newer release can install itself: "Update required",
/// then "Updating…" while it installs. When it can't, UpdateBanner is shown instead.
struct UpdatePanel: View {
    let model: IslandModel

    var body: some View {
        let gate = model.updateGate
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Glyph(symbol: symbol(gate), color: tint(gate))
                Spacer()
                Text(label(gate))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint(gate))
                    .besideNotch(islandWidth: IslandModel.panelWidth, notchWidth: model.notchWidth,
                                 edgeInset: 20, alignment: .trailing)
            }
            .frame(height: model.notchHeight)
            .padding(.horizontal, 20)

            MeasuredScroll {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Mac Island \(model.update?.version ?? "") is out")
                        .font(.system(size: 18, weight: .semibold))
                        .tracking(-0.3)
                    Text(subtitle(gate))
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .foregroundStyle(Crystal.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    HStack(spacing: 10) {
                        CapsuleButton(title: isInstalling(gate) ? "Updating…" : "Update now",
                                      background: isInstalling(gate) ? Crystal.button : Crystal.emerald,
                                      foreground: isInstalling(gate) ? Crystal.tertiary : Color(hex: 0x00140B)) {
                            model.installUpdate?()
                        }
                        .disabled(isInstalling(gate))
                    }
                    .padding(.top, 14)
                }
                .padding(.top, 10)
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
        }
    }

    private func isInstalling(_ gate: UpdateGate) -> Bool {
        if case .installing = gate { return true }
        return false
    }

    private func symbol(_ gate: UpdateGate) -> String {
        switch gate {
        case .installing: "arrow.triangle.2.circlepath"
        default: "arrow.down.circle"
        }
    }

    private func tint(_ gate: UpdateGate) -> Color {
        switch gate {
        case .installing: Crystal.emerald
        default: Crystal.amber
        }
    }

    private func label(_ gate: UpdateGate) -> String {
        switch gate {
        case .installing: "Updating…"
        default: "Update required"
        }
    }

    private func subtitle(_ gate: UpdateGate) -> String {
        switch gate {
        case .installing: "Downloading and installing; the island restarts by itself."
        default: "You have \(model.currentVersion). Update to keep using the island; your settings and permissions stay."
        }
    }
}

/// A newer release that can't install itself here (permissions, signature, a failed attempt):
/// one line under the island's content, linking to the release to download by hand.
struct UpdateBanner: View {
    let model: IslandModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Crystal.amber)
            Text("Mac Island \(model.update?.version ?? "") available")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Crystal.body)
                .lineLimit(1)
            Spacer(minLength: 8)
            CapsuleButton(title: "Download", background: Crystal.button, foreground: Crystal.text) {
                NSWorkspace.shared.open(model.update?.pageURL ?? ReleaseInfo.releasesPage)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

