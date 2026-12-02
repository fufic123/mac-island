import AppKit
import IslandCore
import SwiftUI

/// Shown instead of the sessions while a newer release isn't installed: "Update required", then
/// "Updating…" while it installs, or "Update now" again (and the manual download) if it failed.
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
                        .foregroundStyle(isFailed(gate) ? Crystal.rubyText : Crystal.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    HStack(spacing: 10) {
                        if isFailed(gate) {
                            CapsuleButton(title: "Download manually", background: Crystal.button, foreground: Crystal.text) {
                                NSWorkspace.shared.open(model.update?.pageURL ?? ReleaseInfo.releasesPage)
                            }
                        }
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

    private func isFailed(_ gate: UpdateGate) -> Bool {
        if case .failed = gate { return true }
        return false
    }

    private func symbol(_ gate: UpdateGate) -> String {
        switch gate {
        case .failed: "exclamationmark.triangle"
        case .installing: "arrow.triangle.2.circlepath"
        default: "arrow.down.circle"
        }
    }

    private func tint(_ gate: UpdateGate) -> Color {
        switch gate {
        case .failed: Crystal.ruby
        case .installing: Crystal.emerald
        default: Crystal.amber
        }
    }

    private func label(_ gate: UpdateGate) -> String {
        switch gate {
        case .installing: "Updating…"
        case .failed: "Update failed"
        default: "Update required"
        }
    }

    private func subtitle(_ gate: UpdateGate) -> String {
        switch gate {
        case .failed(_, let message): "\(message) Try again, or download it and replace the app in Applications."
        case .installing: "Downloading and installing; the island restarts by itself."
        default: "You have \(model.currentVersion). Update to keep using the island; your settings and permissions stay."
        }
    }
}
