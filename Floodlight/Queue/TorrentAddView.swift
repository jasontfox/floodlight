import SwiftUI
import UniformTypeIdentifiers

struct TorrentAddView: View {
    private enum Operation: Equatable {
        case submit, checkQueue
    }

    @Environment(\.dismiss) private var dismiss
    @Bindable var model: TorrentAddModel
    let finish: (TorrentAddModel.QueueNotice) -> Void

    @State private var showsImporter = false
    @State private var selectedFile: URL?
    @State private var defaultRequest = UUID()
    @State private var browseRequest: UUID?
    @State private var operation: Operation?

    private var busy: Bool { operation != nil || model.isRunning }

    var body: some View {
        NavigationStack {
            Form {
                sourceSection
                    .disabled(!model.canEdit || busy || selectedFile != nil)
                locationSection
                    .disabled(!model.canEdit || busy)
                Section {
                    if let feedback = model.feedback {
                        Text(feedback)
                            .accessibilityIdentifier("add-feedback")
                    }
                    if busy {
                        ProgressView(operation == .checkQueue ? "Checking the queue…" : "Adding torrent…")
                    }
                    if model.requiresQueueCheck {
                        Button("Check Queue") { operation = .checkQueue }
                            .disabled(busy)
                            .accessibilityIdentifier("add-check-queue")
                    } else {
                        Button("Add Torrent") { operation = .submit }
                            .disabled(!model.canSubmit || busy || selectedFile != nil)
                            .accessibilityIdentifier("add-submit")
                    }
                }
            }
            .navigationTitle("Add Torrent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(busy)
                        .accessibilityIdentifier("add-cancel")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls): selectedFile = urls.first
            case .failure(let error):
                let cocoaError = error as NSError
                if cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != NSUserCancelledError {
                    model.fileImportFailed()
                }
            }
        }
        .task(id: selectedFile) {
            guard let selectedFile else { return }
            await model.importFile(selectedFile)
            self.selectedFile = nil
        }
        .task(id: defaultRequest) {
            await model.loadDefault()
        }
        .task(id: browseRequest) {
            guard browseRequest != nil else { return }
            await model.browse()
        }
        .task(id: operation) {
            guard let operation else { return }
            let notice: TorrentAddModel.QueueNotice? = switch operation {
            case .submit: await model.submit()
            case .checkQueue: await model.checkQueue()
            }
            if let notice, !Task.isCancelled { finish(notice) }
            self.operation = nil
        }
    }

    private var sourceSection: some View {
        Section("Source") {
            Button("Choose .torrent File") {
                model.selectFile()
                showsImporter = true
            }
            .disabled(model.isReadingFile)
            .accessibilityIdentifier("add-source-file")
            .accessibilityAddTraits(model.usesFile ? .isSelected : [])

            Button("URL or magnet link") { model.selectLink() }
                .disabled(model.isReadingFile)
                .accessibilityIdentifier("add-source-link")
                .accessibilityAddTraits(model.usesLink ? .isSelected : [])

            if model.usesFile {
                if let name = model.fileName {
                    Text(name)
                        .accessibilityIdentifier("add-filename")
                }
                if model.isReadingFile {
                    ProgressView("Reading file…")
                }
                if let problem = model.fileProblem {
                    Text(problem)
                        .accessibilityIdentifier("add-file-error")
                }
            }

            if model.usesLink {
                TextField("URL or magnet link", text: $model.link, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("add-link")

                Text("Deluge fetches HTTP(S) links and may log the full link you submit, including magnet links.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if model.hasInvalidLink {
                    Text("Enter a valid HTTP(S) URL or magnet link of 8 KiB or less.")
                        .accessibilityIdentifier("add-link-error")
                }
            }
        }
    }

    private var locationSection: some View {
        Section("Download Location") {
            locationChoice("Server Default", custom: false, id: "add-location-default")
            if let location = model.defaultLocation {
                Text(location)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("add-default-path")
            } else if model.isLoadingDefault {
                ProgressView("Reading server location…")
            } else if model.defaultLookupFailed {
                Text("Could not read the server’s default location. Retry to use a custom folder.")
                Button("Retry Default Location") { defaultRequest = UUID() }
                    .accessibilityIdentifier("add-location-retry")
            }

            locationChoice("Custom", custom: true, id: "add-location-custom")
            if model.usesCustomLocation {
                TextField("Absolute server path", text: Binding(get: { model.path }, set: model.editPath))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("add-location-path")

                if model.defaultLocation != nil && !model.validCustomPath {
                    Text("Enter an absolute path in the server’s path format.")
                        .accessibilityIdentifier("add-location-error")
                }

                Button("Browse Folders") { browseRequest = UUID() }
                    .disabled(!model.validCustomPath || model.isBrowsing)
                    .accessibilityIdentifier("add-browse")
                if model.isBrowsing {
                    ProgressView("Reading folders…")
                }
                if model.browseFailed {
                    Text("Could not browse folders. Enter a server path or try again.")
                        .accessibilityIdentifier("add-browse-error")
                }
                if model.browseCompleted && model.folders.isEmpty {
                    Text("No folders found.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(model.folders.enumerated()), id: \.offset) { index, folder in
                    Button(folder) { model.editPath(folder) }
                        .accessibilityIdentifier("add-folder-\(index)")
                }
            }
        }
    }

    private func locationChoice(_ title: LocalizedStringKey, custom: Bool, id: String) -> some View {
        let isSelected = model.usesCustomLocation == custom
        return Button {
            model.chooseCustomLocation(custom)
        } label: {
            HStack {
                Text(title)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
