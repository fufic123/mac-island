import SwiftUI

/// Removing a row from the island, shared by session rows and the others (jobs, chats, Cowork):
/// the hovered row's ✕ slides it left onto a red Remove, which removes it; right-click has Remove
/// too. One row at a time is slid open (`IslandModel.removingSessionId`).
struct RowRemoval {
    /// This row is slid open on its Remove button.
    var isRemoving: Bool
    /// Some row is slid open: a click on a row closes it instead of acting.
    var isAnyRemoving: Bool
    /// The ✕: slides the row open on Remove, or shut again.
    let toggle: () -> Void
    let close: () -> Void
    let remove: () -> Void

    /// For the row reporting `id` as its frame; `remove` takes it out of the island.
    @MainActor
    init(model: IslandModel, id: String, remove: @escaping () -> Void) {
        isRemoving = model.removingSessionId == id
        isAnyRemoving = model.removingSessionId != nil
        toggle = { model.removingSessionId = model.removingSessionId == id ? nil : id }
        close = { model.removingSessionId = nil }
        self.remove = {
            withAnimation(Crystal.collapse) {
                remove()
                model.removingSessionId = nil
            }
        }
    }
}

/// Small ✕ at the trailing edge of a hovered row: slides the row open on its Remove button. Only
/// a click slides it, never a swipe, so a two-finger page swipe can't uncover anything.
struct RowRemoveButton: View {
    let removal: RowRemoval

    var body: some View {
        Button(action: removal.toggle) {
            Image(systemName: "xmark")
        }
        .buttonStyle(RemoveButtonStyle())
        .pointingHand()
        .help("Remove from Island")
        .accessibilityLabel("Remove from Island")
        .padding(.leading, 2)
    }
}

extension View {
    /// Right-click Remove, and the slide onto the red Remove the ✕ uncovers.
    @ViewBuilder
    func removable(_ removal: RowRemoval?, radius: CGFloat) -> some View {
        if let removal {
            contextMenu {
                Button("Remove", action: removal.remove)
            }
            .offset(x: removal.isRemoving ? -IslandModel.removeRevealWidth : 0)
            // Uncovered behind the row as it slides left.
            .background(alignment: .trailing) { ConfirmRemoveButton(removal: removal, radius: radius) }
            // The panel's content is laid out unanimated (see IslandView); the slide moves anyway.
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: removal.isRemoving)
        } else {
            self
        }
    }
}

/// The big red Remove the ✕ uncovers; only this removes the row.
private struct ConfirmRemoveButton: View {
    let removal: RowRemoval
    let radius: CGFloat

    var body: some View {
        Button(action: removal.remove) {
            VStack(spacing: 4) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                Text("Remove")
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .buttonStyle(ConfirmRemoveButtonStyle(radius: radius))
        .frame(width: IslandModel.removeRevealWidth - 8)
        .padding(.vertical, 4)
        .opacity(removal.isRemoving ? 1 : 0)
        .allowsHitTesting(removal.isRemoving)
        .pointingHand(removal.isRemoving)
        .accessibilityHidden(!removal.isRemoving)
        .accessibilityLabel("Remove from Island")
    }
}

/// The row's ✕: a quiet disc like the key cap beside it, ruby while pressed.
private struct RemoveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(configuration.isPressed ? Crystal.rubyText : Crystal.secondary)
            .frame(width: 20, height: 20)
            .background {
                Circle().fill(configuration.isPressed ? Crystal.ruby.opacity(0.22) : Crystal.keyCap)
            }
            .glassEdge(Circle(), strength: 0.5)
            .contentShape(Circle())
    }
}

/// The Remove a row slides away from: ruby, full strength while pressed.
private struct ConfirmRemoveButtonStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(configuration.isPressed ? Crystal.ruby : Crystal.ruby.opacity(0.75))
            )
            .contentShape(Rectangle())
    }
}
