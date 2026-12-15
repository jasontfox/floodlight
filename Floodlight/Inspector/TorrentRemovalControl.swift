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
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Checking removal for \(name)")
                .accessibilityIdentifier("inspector-remove-progress")
        } else if actions.requiresRemovalRefresh(for: id) {
            button("Refresh", icon: "arrow.clockwise", identifier: "inspector-remove-refresh") {
                actions.refreshRemoval(id: id, expectedScope: scope)
            }
            .accessibilityLabel("Refresh removal for \(name)")
        } else {
            button("Remove Torrent", icon: "trash", identifier: "inspector-remove") {
                guard actions.matchesCurrentScope(scope), !actions.isRunning,
                      !actions.requiresStorageRefresh(for: id) else { return }
                confirm(Confirmation(id: id, name: name, scope: scope))
            }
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
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minWidth: 44, minHeight: 44)
                .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(actions.isRunning || !actions.matchesCurrentScope(scope))
        .accessibilityIdentifier(identifier)
    }
}
