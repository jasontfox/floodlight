import SwiftUI
import UniformTypeIdentifiers

struct TorrentAddView: View {
    private enum Operation: Equatable {
        case submit, checkQueue
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Bindable var model: TorrentAddModel
    let finish: (TorrentAddModel.QueueNotice) -> Void

    @State private var showsImporter = false
    @State private var selectedFile: URL?
    @State private var defaultRequest = UUID()
    @State private var browseRequest: UUID?
    @State private var operation: Operation?

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }
    private var busy: Bool { operation != nil || model.isRunning }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    sourceSection
                        .disabled(!model.canEdit || busy || selectedFile != nil)
                    titleSection
                        .disabled(!model.hasTitleSource || !model.canEdit || busy || selectedFile != nil)
                    locationSection
                        .disabled(!model.canEdit || busy)
                    if let feedback = model.feedback {
                        Section {
                            Text(feedback)
                                .accessibilityIdentifier("add-feedback")
                                .id("add-feedback")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.feedback) { _, feedback in
                    if feedback != nil { scroll.scrollTo("add-feedback", anchor: .bottom) }
                }
            }
            .background(palette.background.ignoresSafeArea())
            .foregroundStyle(palette.primaryText)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                submissionControls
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
        .tint(palette.accent)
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
        .task(id: model.titlePreviewRequest) { [request = model.titlePreviewRequest] in
            await model.prepareTitlePreview(for: request)
        }
        .onDisappear { model.cancelTitlePreview() }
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

    private var submissionControls: some View {
        VStack(spacing: 8) {
            Divider()
            if busy {
                ProgressView(operation == .checkQueue ? "Checking the queue…" : "Adding torrent…")
            }
            if model.requiresQueueCheck {
                Button {
                    operation = .checkQueue
                } label: {
                    submissionLabel("Check Queue")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                .accessibilityIdentifier("add-check-queue")
            } else {
                Button {
                    operation = .submit
                } label: {
                    submissionLabel("Add Torrent")
                        .foregroundStyle(palette.actionText)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.action)
                .disabled(!model.canSubmit || busy || selectedFile != nil)
                .accessibilityIdentifier("add-submit")
            }
        }
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(palette.background)
    }

    private func submissionLabel(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private var titleSection: some View {
        card("Display title") {
            VStack(spacing: 8) {
                titleChoice("Use converted", original: false, id: "add-title-converted") {
                    if !model.hasTitleSource {
                        Text("Choose a file or enter a link to preview the title.")
                    } else {
                        switch model.titlePreview {
                        case .waitingForName:
                            Text("The name will appear after Deluge reads the metadata.")
                        case .preparing:
                            ProgressView("Preparing title…")
                        case .ready(_, let converted):
                            if converted == nil {
                                Text("No title suggestion found.")
                            }
                        }
                    }
                }
                .disabled(!canChooseConvertedTitle)

                if model.convertedTitle != nil {
                    TextField("Converted display title", text: Binding(
                        get: { model.convertedTitle ?? "" },
                        set: model.editConvertedTitle
                    ), axis: .vertical)
                    .font(.headline)
                    .lineLimit(1...3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(palette.background, in: .rect(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(palette.border)
                    }
                    .disabled(model.usesOriginalTitle)
                    .accessibilityLabel("Converted display title")
                    .accessibilityIdentifier("add-title-converted-field")
                }

                titleChoice("Use original", original: true, id: "add-title-original") {
                    switch model.titlePreview {
                    case .waitingForName:
                        EmptyView()
                    case .preparing(let original), .ready(let original, _):
                        Text(verbatim: original)
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("add-title-preview")
        }
    }

    private var canChooseConvertedTitle: Bool {
        if case .ready(_, nil) = model.titlePreview { return false }
        return true
    }

    private func titleChoice<Detail: View>(
        _ title: LocalizedStringKey,
        original: Bool,
        id: String,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        let selected = model.hasTitleSource && model.usesOriginalTitle == original
        return Button {
            model.chooseOriginalTitle(original)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? palette.accent : palette.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    detail()
                }
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? palette.selectedControl : palette.surface, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? palette.accent : palette.border)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func card<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(palette.surface, in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(palette.border)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
        }
        .listSectionSpacing(12)
    }

    private var sourceSection: some View {
        card("Source") {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                sourceButton("File", icon: "doc", selected: model.usesFile) {
                    model.selectFile()
                    showsImporter = true
                }
                .accessibilityIdentifier("add-source-file")

                sourceButton("URL", icon: "link", selected: model.usesLink) {
                    model.selectLink()
                }
                .accessibilityIdentifier("add-source-link")
            }
            .disabled(model.isReadingFile)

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

    private func sourceButton(
        _ title: LocalizedStringKey,
        icon: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(palette.accent)
                .background(selected ? palette.selectedControl : palette.background, in: .capsule)
                .overlay {
                    Capsule().strokeBorder(selected ? palette.accent : palette.border)
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var locationSection: some View {
        card("Download location") {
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
