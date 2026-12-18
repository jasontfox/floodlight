import SwiftUI

struct TorrentTransferControls: View {
    let actions: TorrentTransferActions
    let id: String
    let name: String
    let state: String
    let scope: TorrentTransferActions.Scope
    let palette: BrandPalette
    let isQueue: Bool

    private var identifier: String { isQueue ? "queue-transfer" : "inspector-transfer" }

    private var isSuppressed: Bool {
        actions.isUpdatingStorage(id: id) || (actions.isRemoving(id: id) && !isQueue)
    }

    var isPresented: Bool {
        !isSuppressed && (actions.pendingID == id || actions.feedback(for: id) != nil
            || TorrentTransferCommand.available(for: state) != nil)
    }

    var body: some View {
        if isPresented {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if actions.pendingID == id {
            ProgressView()
                .tint(palette.accent)
                .frame(minWidth: 44, maxWidth: isQueue ? nil : .infinity, minHeight: 44)
                .padding(.trailing, isQueue ? 12 : 0)
                .accessibilityLabel(actions.isRemoving(id: id)
                    ? Text("Checking removal for \(name)") : Text("Updating transfer for \(name)"))
                .accessibilityIdentifier(elementID("progress"))
        } else if actions.feedback(for: id) != nil {
            transferButton("Refresh", icon: "arrow.clockwise", label: "Refresh transfer for \(name)", id: elementID("refresh")) {
                actions.refresh(id: id, expectedScope: scope)
            }
        } else if let command = TorrentTransferCommand.available(for: state) {
            switch command {
            case .pause:
                transferButton("Pause", icon: "pause.fill", label: "Pause \(name)", id: elementID()) {
                    actions.perform(.pause, id: id, initialState: state, expectedScope: scope)
                }
            case .resume:
                transferButton("Resume", icon: "play.fill", label: "Resume \(name)", id: elementID()) {
                    actions.perform(.resume, id: id, initialState: state, expectedScope: scope)
                }
            }
        }
    }

    @ViewBuilder
    var feedback: some View {
        if actions.pendingID != id, let feedback = actions.feedback(for: id) {
            feedbackText(feedback)
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(elementID("feedback"))
        }
    }

    private func feedbackText(_ feedback: TorrentTransferActions.Feedback) -> Text {
        switch feedback {
        case .unsent(let message): Text("Action unsent. \(message)")
        case .rejected(let message): Text("Action rejected. \(message)")
        case .unconfirmed: Text("Outcome unconfirmed")
        case .refreshRequired: Text("Could not confirm the transfer state")
        }
    }

    private func elementID(_ suffix: String? = nil) -> String {
        [identifier, suffix, isQueue ? id : nil].compactMap { $0 }.joined(separator: "-")
    }

    private func transferButton(
        _ title: LocalizedStringKey,
        icon: String,
        label: LocalizedStringKey,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if isQueue {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                    .contentShape(.rect(cornerRadius: 10))
            } else {
                TorrentInspectorActionLabel(
                    title: title, icon: icon, foreground: palette.actionText, fill: palette.action
                )
            }
        }
        .buttonStyle(.plain)
        .padding(.trailing, isQueue ? 12 : 0)
        .disabled(actions.isRunning || actions.requiresRemovalRefresh(for: id)
            || (actions.feedback(for: self.id) == nil && actions.requiresStorageRefresh(for: self.id)))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

struct TorrentInspectorActionLabel: View {
    let title: LocalizedStringKey
    let icon: String
    let foreground: Color
    let fill: Color

    var body: some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .background(fill, in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
    }
}
