import SwiftUI

struct TorrentStorageControls: View {
    private struct Target: Identifiable {
        let id: String
        let name: String
        let scope: TorrentTransferActions.Scope
    }

    private struct MoveTarget: Identifiable {
        let target: Target
        let location: String
        var id: String { target.id }
    }

    @State private var moveTarget: MoveTarget?
    @State private var recheckTarget: Target?

    let model: TorrentInspectorModel
    let actions: TorrentTransferActions
    let scope: TorrentTransferActions.Scope
    let palette: BrandPalette

    private var isCurrent: Bool { actions.matchesCurrentScope(scope) && !model.isRemoved }
    private var canRefresh: Bool {
        isCurrent && !actions.isRunning && !actions.requiresRemovalRefresh(for: model.hash)
    }

    private var canSubmit: Bool {
        canRefresh && !actions.requiresStorageRefresh(for: model.hash)
            && TorrentStorageStatus(
                hash: model.hash,
                state: model.state,
                location: model.downloadLocation,
                progress: model.progress,
                message: nil,
                hasMetadata: model.hasStorageMetadata
            ).canSubmit
    }

    private var moveLocation: String? {
        guard let location = model.downloadLocation, TorrentStoragePath.matches(location, location) else {
            return nil
        }
        return location
    }

    private var isConfirmingRecheck: Binding<Bool> {
        Binding(get: { recheckTarget != nil }, set: { if !$0 { recheckTarget = nil } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.hasLoaded(.overview) || model.downloadLocation != nil,
               let location = model.rows(.storage).first(where: { $0.id == "download_location" }) {
                InspectorFieldsView(fields: [location])
            }
            button("Move Download Location", icon: "folder", id: "inspector-storage-move") {
                guard canSubmit, let location = moveLocation else { return }
                moveTarget = MoveTarget(target: capture(), location: location)
            }
            .disabled(!canSubmit || moveLocation == nil)

            button("Force Recheck", icon: "checkmark.circle", id: "inspector-storage-recheck") {
                guard canSubmit else { return }
                recheckTarget = capture()
            }
            .disabled(!canSubmit)

            if actions.isUpdatingStorage(id: model.hash) {
                ProgressView("Reading storage status…")
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }

            if let progress = actions.storageProgress(for: model.hash) {
                feedbackText(progress)
                    .accessibilityIdentifier("inspector-storage-feedback")
                if progress.feedback == .unconfirmed, let status = progress.status {
                    activeStatus(status)
                }
            }

            if let error = actions.storageReadFailure(for: model.hash) {
                Text("Could not refresh storage status. \(error)")
                    .accessibilityIdentifier("inspector-storage-refresh-error")
            }

            button("Refresh", icon: "arrow.clockwise", id: "inspector-storage-refresh") {
                actions.refreshStorage(id: model.hash, expectedScope: scope)
            }
            .disabled(!canRefresh)
            .accessibilityLabel("Refresh storage status")
        }
        .font(.subheadline)
        .foregroundStyle(palette.secondaryText)
        .sheet(item: $moveTarget) { move in
            MoveSheet(torrent: move.target.name, location: move.location) { destination in
                guard canSubmit, model.hash == move.target.id,
                      let current = moveLocation,
                      TorrentStoragePath.matches(move.location, current),
                      TorrentStoragePath.canMove(from: current, to: destination) else { return }
                actions.performStorage(.move(destination: destination), id: move.target.id, expectedScope: move.target.scope)
            }
        }
        .alert(
            "Force Recheck \(recheckTarget?.name ?? "")?",
            isPresented: isConfirmingRecheck,
            presenting: recheckTarget
        ) { target in
            Button("Force Recheck") {
                guard canSubmit, model.hash == target.id else { return }
                actions.performStorage(.recheck, id: target.id, expectedScope: target.scope)
            }
            .accessibilityIdentifier("inspector-storage-recheck-confirm")

            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("inspector-storage-cancel")
        } message: { _ in
            Text("Deluge verifies the torrent’s existing pieces and may interrupt transfers.")
        }
        .onChange(of: isCurrent) { _, current in
            if !current {
                moveTarget = nil
                recheckTarget = nil
            }
        }
    }

    private func capture() -> Target {
        Target(id: model.hash, name: model.name, scope: scope)
    }

    @ViewBuilder
    private func feedbackText(_ progress: TorrentStorageProgress) -> some View {
        switch (progress.command, progress.feedback) {
        case (_, .unsent(let message)): Text("Storage action unsent. \(message)")
        case (_, .rejected(let message)): Text("Storage action rejected. \(message)")
        case (_, .failed(let message)): Text(message)
        case (.move, .completed): Text("Download location updated")
        case (.move, .unconfirmed): Text("Move outcome unconfirmed")
        case (.move, .waiting):
            if progress.status?.state == "Moving" {
                Text("Moving")
            } else {
                Text("Waiting for Deluge to report the download location")
            }
        case (.recheck, .completed): Text("Recheck complete")
        case (.recheck, .unconfirmed): Text("Recheck outcome unconfirmed")
        case (.recheck, .waiting):
            if let status = progress.status, status.state == "Checking" {
                activeStatus(status)
            } else {
                Text("Waiting for Deluge to report the recheck")
            }
        }
    }

    @ViewBuilder
    private func activeStatus(_ status: TorrentStorageStatus) -> some View {
        switch status.state {
        case "Moving":
            Text("Moving")
        case "Checking":
            if let percent = status.progress {
                Text("Checking · \(InspectorFormat.percent(percent))")
            } else {
                Text("Checking")
            }
        default:
            EmptyView()
        }
    }

    private func button(
        _ title: LocalizedStringKey,
        icon: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minWidth: 44, minHeight: 44)
                .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accent)
        .accessibilityIdentifier(id)
    }

    private struct MoveSheet: View {
        @Environment(\.dismiss) private var dismiss
        @State private var destination = ""
        @FocusState private var destinationFocused: Bool

        let torrent: String
        let location: String
        let move: (String) -> Void

        private var valid: Bool { TorrentStoragePath.canMove(from: location, to: destination) }

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        InspectorFieldsView(fields: [
                            .init(id: "storage-torrent", label: String(localized: "Torrent"), value: torrent),
                            .init(id: "storage-source", label: String(localized: "Current download location"), value: location)
                        ])

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Destination path")
                                .font(.headline)
                            TextField("Absolute server path", text: $destination)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($destinationFocused)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded {
                                    destinationFocused = true
                                })
                                .accessibilityIdentifier("inspector-storage-destination")
                            if !destination.isEmpty && !valid {
                                Text("Enter a different absolute path in the server’s path format.")
                                    .font(.footnote)
                            }
                        }

                        Text("Choose a folder without conflicting files. Deluge can keep an existing destination file and remove the source copy.")
                            .font(.subheadline)

                        Button {
                            guard valid else { return }
                            move(destination)
                            dismiss()
                        } label: {
                            Text("Move Download Location")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!valid)
                        .accessibilityIdentifier("inspector-storage-move-confirm")
                    }
                    .padding(16)
                }
                .navigationTitle("Move Download Location")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("inspector-storage-cancel")
                    }
                }
            }
        }
    }
}
