import SwiftUI
import UIKit

struct ServerView: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focusedField: Field?
    @Bindable var connection: ConnectionStore

    private enum Field {
        case url
        case password
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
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

                Text("Password")
                    .font(.subheadline.weight(.semibold))
                SecureField("Deluge Web password", text: $connection.draftPassword)
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)
                    .accessibilityLabel("Deluge Web password")
                    .accessibilityIdentifier("server-password")

                Button {
                    focusedField = nil
                    Task { await connection.saveAndTest() }
                } label: {
                    Text("Save & Test")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(palette.actionText)
                        .background(palette.action, in: .rect(cornerRadius: 10))
                        .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("server-save-test")
            }
            .textFieldStyle(.roundedBorder)
            .disabled(connection.isWorking || connection.confirmation != nil)

            if let confirmation = connection.confirmation {
                confirmationView(confirmation)
            }

            if connection.isWorking {
                ProgressView("Checking connection")
            } else {
                Text(connection.result ?? connection.status.title)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityIdentifier("server-result")
            }

            if connection.savedEndpoint != nil {
                Button("Forget connection", role: .destructive) {
                    focusedField = nil
                    Task { await connection.forget() }
                }
                .disabled(connection.isWorking || connection.confirmation != nil)
                .accessibilityIdentifier("server-forget")
            }
        }
        .foregroundStyle(palette.primaryText)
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
                Button("Copy fingerprint", systemImage: "document.on.document") {
                    UIPasteboard.general.string = fingerprint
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
                Task { await connection.acceptConfirmation() }
            } label: {
                Text(accept)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(acceptID)

            Button(decline, role: .cancel) {
                connection.declineConfirmation()
            }
            .accessibilityIdentifier(declineID)
        }
    }
}
