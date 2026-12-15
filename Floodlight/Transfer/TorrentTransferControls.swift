import SwiftUI

struct TorrentTransferControls: View {
    let actions: TorrentTransferActions
    let id: String
    let name: String
    let state: String
    let palette: BrandPalette
    let isQueue: Bool

    private var identifier: String { isQueue ? "queue-transfer" : "inspector-transfer" }

    var body: some View {
        if actions.pendingID == id {
            ProgressView()
                .tint(palette.accent)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Updating transfer for \(name)")
                .accessibilityIdentifier(elementID("progress"))
        } else if actions.feedback(for: id) != nil {
            transferButton("Refresh", icon: "arrow.clockwise", label: "Refresh transfer for \(name)", id: elementID("refresh")) {
                actions.refresh(id: id)
            }
        } else if let command = TorrentTransferCommand.available(for: state) {
            switch command {
            case .pause:
                transferButton("Pause", icon: "pause.fill", label: "Pause \(name)", id: elementID()) {
                    actions.perform(.pause, id: id, initialState: state)
                }
            case .resume:
                transferButton("Resume", icon: "play.fill", label: "Resume \(name)", id: elementID()) {
                    actions.perform(.resume, id: id, initialState: state)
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
            Label(title, systemImage: icon)
                .labelStyle(.automatic)
                .modifier(TransferLabelStyle(isQueue: isQueue))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, isQueue ? 0 : 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(actions.isRunning)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

private struct TransferLabelStyle: ViewModifier {
    let isQueue: Bool

    func body(content: Content) -> some View {
        if isQueue {
            content.labelStyle(.iconOnly)
        } else {
            content.labelStyle(.titleAndIcon)
        }
    }
}
