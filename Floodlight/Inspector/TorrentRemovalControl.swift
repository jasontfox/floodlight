import SwiftUI

struct TorrentRemovalControl: View {
    struct Confirmation {
        let id: String
        let name: String
        let scope: TorrentTransferActions.Scope
    }

    let actions: TorrentTransferActions
    let id: String
    let name: String
    let scope: TorrentTransferActions.Scope
    let palette: BrandPalette
    let confirm: (Confirmation) -> Void

    var body: some View {
        if actions.isRemoving(id: id) {
            ProgressView()
                .tint(palette.accent)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("Checking removal for \(name)")
                .accessibilityIdentifier("inspector-remove-progress")
        } else if actions.requiresRemovalRefresh(for: id) {
            button("Refresh", icon: "arrow.clockwise", identifier: "inspector-remove-refresh") {
                actions.refreshRemoval(id: id, expectedScope: scope)
            }
            .accessibilityLabel("Refresh removal for \(name)")
        } else {
            button("Remove", icon: "trash", identifier: "inspector-remove", role: .destructive) {
                guard actions.matchesCurrentScope(scope), !actions.isRunning,
                      !actions.requiresStorageRefresh(for: id) else { return }
                confirm(Confirmation(id: id, name: name, scope: scope))
            }
            .accessibilityLabel("Remove Torrent")
            .disabled(actions.requiresStorageRefresh(for: id))
        }
    }

    @ViewBuilder
    var feedback: some View {
        if !actions.isRemoving(id: id), let feedback = actions.removalFeedback(for: id) {
            feedbackText(feedback)
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inspector-remove-feedback")
        }
    }

    private func feedbackText(_ feedback: TorrentTransferActions.RemovalFeedback) -> Text {
        switch feedback {
        case .unsent(let message): Text("Removal unsent. \(message)")
        case .rejected(let message): Text("Removal rejected. \(message)")
        case .unconfirmed: Text("Removal unconfirmed")
        case .refreshRequired: Text("Could not confirm whether Deluge still lists this torrent")
        case .stillListed: Text("Deluge still lists this torrent")
        }
    }

    private func button(
        _ title: LocalizedStringKey,
        icon: String,
        identifier: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isDestructive = role == .destructive
        let destructiveFill = Color(red: 1, green: 0.67, blue: 0.69)
        let destructiveText = Color(red: 0.26, green: 0.09, blue: 0.12)
        return Button(role: role, action: action) {
            TorrentInspectorActionLabel(
                title: title,
                icon: icon,
                foreground: isDestructive ? destructiveText : palette.accent,
                fill: isDestructive ? destructiveFill : palette.selectedControl
            )
        }
        .buttonStyle(.plain)
        .disabled(actions.isRunning || !actions.matchesCurrentScope(scope))
        .accessibilityIdentifier(identifier)
    }
}
