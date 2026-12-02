import AppKit
import IslandCore
import SwiftUI
import ApplicationServices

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

/// Replies to a terminal without a scripting interface are pasted in, which needs Accessibility.
/// Shown once, after a reply had to go to the clipboard for lack of it.
struct AccessibilityBanner: View {
    let model: IslandModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Crystal.amber)
            Text("Allow Accessibility to send replies to \(model.asksAccessibilityFor ?? "this terminal")")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Crystal.body)
                .lineLimit(2)
            Spacer(minLength: 8)
            CapsuleButton(title: "Open Settings", background: Crystal.button, foreground: Crystal.text) {
                // Adds the island to the list (switched off), then opens the pane to switch it on.
                let prompt = "AXTrustedCheckOptionPrompt" as CFString
                _ = AXIsProcessTrustedWithOptions([prompt: false] as CFDictionary)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                model.asksAccessibilityFor = nil
            }
            Button {
                model.asksAccessibilityFor = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Crystal.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}
