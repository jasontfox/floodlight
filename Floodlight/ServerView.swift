import SwiftUI
import UIKit

struct ServerView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var focusedField: Field?
    @State private var editor: Editor?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @Bindable var connection: ConnectionStore

    private enum Field {
        case url
        case password
        case name
    }

    private enum Editor {
        case add
        case edit
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }
    private var mutationsDisabled: Bool { connection.isWorking || connection.confirmation != nil }

    private var title: LocalizedStringKey {
        switch editor {
        case .add: "Add Server"
        case .edit: "Edit Server"
        case nil: "Server"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("server-title")

                if let editor {
                    form
                    if editor == .edit { forgetButton }
                } else if connection.status == .storageUnavailable {
                    unavailable
                } else if let endpoint = connection.savedEndpoint {
                    profileCard(endpoint)
                } else {
                    Button {
                        openEditor(.add)
                    } label: {
                        actionLabel { Label("Add Server", systemImage: "plus") }
                    }
                    .buttonStyle(.plain)
                    .disabled(connection.isWorking)
                    .accessibilityIdentifier("server-add")
                }
            }
            .foregroundStyle(palette.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: editor) {
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: connection.status) { previous, current in
            if previous == .storageUnavailable && current != .storageUnavailable {
                scrollPosition.scrollTo(edge: .top)
            }
        }
    }

    private func profileCard(_ endpoint: DelugeEndpoint) -> some View {
        let connected = connection.status == .connected
        let failed = connection.status == .failed
        let icon = Image(systemName: "server.rack")
            .foregroundStyle(palette.accent)
            .frame(width: 40, height: 40)
            .background(palette.selectedControl, in: .rect(cornerRadius: 10))
            .accessibilityHidden(true)
        let name = Text(connection.savedServerName ?? endpoint.host)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("server-profile-name")
        let status = Label {
            Text(connection.status.title)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: connected ? "checkmark" : failed ? "exclamationmark.triangle" : "circle.fill")
                .imageScale(connected || failed ? .medium : .small)
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(connected ? palette.connected : failed ? palette.paused : palette.secondaryText)
        .accessibilityIdentifier("server-profile-status")

        return card {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) {
                    icon
                    name
                }
                status
            } else {
                HStack(alignment: .top, spacing: 12) {
                    icon
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        status
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Deluge Web URL")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Text(endpoint.baseURL.absoluteString)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("server-profile-url")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let result = connection.result {
                feedback(result)
            }

            Button {
                openEditor(.edit)
            } label: {
                actionLabel(primary: false) { Label("Edit", systemImage: "pencil") }
            }
            .buttonStyle(.plain)
            .disabled(connection.isWorking)
            .accessibilityIdentifier("server-edit")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("server-card")
    }

    private var unavailable: some View {
        card {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.paused)
                .accessibilityHidden(true)

            Text("Saved connection unavailable")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let result = connection.result {
                feedback(result)
            }

            Button {
                connection.retrySavedConnection()
            } label: {
                actionLabel(primary: false) { Text("Retry") }
            }
            .buttonStyle(.plain)
            .disabled(connection.isWorking)
            .accessibilityIdentifier("server-retry")
        }
    }

    private var form: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Deluge Web URL")
                        .font(.subheadline.weight(.semibold))
                    TextField("https://", text: $connection.draftURL)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .url)
                        .accessibilityLabel("Deluge Web URL")
                        .accessibilityIdentifier("server-url")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Password")
                        .font(.subheadline.weight(.semibold))
                    SecureField("Deluge Web password", text: $connection.draftPassword)
                        .textContentType(.password)
                        .focused($focusedField, equals: .password)
                        .accessibilityLabel("Deluge Web password")
                        .accessibilityIdentifier("server-password")

                    if connection.canReuseSavedPassword {
                        Text("Leave blank to keep the saved password.")
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Server name (optional)")
                        .font(.subheadline.weight(.semibold))
                    TextField("Server name", text: $connection.draftName)
                        .focused($focusedField, equals: .name)
                        .accessibilityLabel("Server name (optional)")
                        .accessibilityIdentifier("server-name")
                }

                Button {
                    focusedField = nil
                    if connection.canSaveNameOnly {
                        if connection.saveName() { closeEditor() }
                    } else {
                        Task {
                            if await connection.saveAndTest() { closeEditor() }
                        }
                    }
                } label: {
                    actionLabel {
                        Text(connection.canSaveNameOnly ? "Save Name" : "Save & Test")
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(connection.canSaveNameOnly ? "server-save-name" : "server-save-test")
            }
            .textFieldStyle(.roundedBorder)
            .disabled(mutationsDisabled)

            if let confirmation = connection.confirmation {
                confirmationView(confirmation)
            }

            if connection.isWorking {
                ProgressView("Checking connection")
            } else if let result = connection.serverDraftResult {
                feedback(result)
            }

            Button(action: closeEditor) {
                Text("Cancel")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(palette.accent)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(mutationsDisabled)
            .accessibilityIdentifier("server-cancel")
        }
    }

    private var forgetButton: some View {
        Button(role: .destructive) {
            focusedField = nil
            Task {
                if await connection.forget() { closeEditor() }
            }
        } label: {
            Label("Forget Server", systemImage: "trash")
                .fontWeight(.semibold)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(palette.destructive)
                .background(palette.destructive.opacity(0.10), in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(palette.destructive, lineWidth: 1)
                }
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(mutationsDisabled)
        .accessibilityIdentifier("server-forget")
    }

    private func openEditor(_ mode: Editor) {
        guard !connection.isWorking else { return }
        connection.prepareServerDraft()
        editor = mode
    }

    private func closeEditor() {
        focusedField = nil
        connection.prepareServerDraft()
        editor = nil
    }

    private func feedback(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("server-result")
    }

    private func actionLabel<Content: View>(
        primary: Bool = true, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .fontWeight(.semibold)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(primary ? palette.actionText : palette.primaryText)
            .background(primary ? palette.action : palette.selectedControl, in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(palette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func confirmationView(_ confirmation: ConnectionStore.Confirmation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch confirmation {
            case .unencrypted(let endpoint):
                Text("Unencrypted HTTP connection")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Your password will be sent unencrypted to **\(endpoint.host)** on port **\(endpoint.port)**.")
                confirmationButtons(
                    accept: "Continue with HTTP", acceptID: "server-http-continue",
                    decline: "Cancel", declineID: "server-http-cancel"
                )
            case .certificate(let endpoint, let fingerprint):
                Text("Verify the server certificate")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("**\(endpoint.host)** on port **\(endpoint.port)**")
                Text("Before trusting this certificate, compare its SHA-256 fingerprint with the one on your server or ask your server administrator to verify it.")
                Text(fingerprint)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("server-certificate-fingerprint")
                Button {
                    UIPasteboard.general.string = fingerprint
                } label: {
                    Label("Copy fingerprint", systemImage: "document.on.document")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("server-certificate-copy")
                confirmationButtons(
                    accept: "Trust certificate", acceptID: "server-certificate-accept",
                    decline: "Decline", declineID: "server-certificate-decline"
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(palette.selectedControl, in: .rect(cornerRadius: 10))
    }

    private func confirmationButtons(
        accept: LocalizedStringKey,
        acceptID: String,
        decline: LocalizedStringKey,
        declineID: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task {
                    if await connection.acceptConfirmation() { closeEditor() }
                }
            } label: {
                Text(accept)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(acceptID)

            Button(role: .cancel, action: connection.declineConfirmation) {
                Text(decline)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier(declineID)
        }
    }
}
