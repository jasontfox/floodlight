import Foundation
import Observation

@MainActor
@Observable
final class TorrentAddModel {
    enum QueueNotice: Equatable {
        case added
        case refreshing
        case unconfirmed

        var message: String {
            switch self {
            case .added: String(localized: "Torrent added.")
            case .refreshing: String(localized: "Torrent added. The queue may take a moment to update.")
            case .unconfirmed: String(localized: "Add outcome unconfirmed. Check whether the torrent appeared before adding it again.")
            }
        }
    }

    enum TitlePreview: Equatable {
        case waitingForName
        case preparing(original: String)
        case ready(original: String, converted: String?)
    }

    private enum SourceChoice {
        case file, link
    }

    let scope: TorrentTransferActions.Scope
    private let queue: TorrentQueueModel
    private let matchesScope: () -> Bool
    private let send: (TorrentAddSource, String?) async throws -> TorrentAddOutcome
    private let snapshot: () async throws -> TorrentSnapshot
    private let readDefault: () async throws -> String
    private let readFolders: (String) async throws -> [String]
    private let suggestTitle: (String) async throws -> String?
    private var isTitlePreviewClosed = false

    private var choice: SourceChoice?
    private var file: TorrentAddSource?
    private var folderRequest = UUID()
    private var hasEditedPath = false
    private(set) var isReadingFile = false
    private(set) var fileProblem: String?
    private(set) var defaultLocation: String?
    private(set) var defaultLookupFailed = false
    private(set) var isLoadingDefault = false
    private(set) var isBrowsing = false
    private(set) var browseFailed = false
    private(set) var browseCompleted = false
    private(set) var folders: [String] = []
    private(set) var usesCustomLocation = false
    private(set) var path = ""
    private(set) var isRunning = false
    private(set) var requiresQueueCheck = false
    private(set) var feedback: String?

    private(set) var titlePreview: TitlePreview = .waitingForName
    private(set) var titlePreviewRequest = UUID()
    private(set) var usesOriginalTitle = false
    private var editedTitle: String?
    var hasTitleSource: Bool { source != nil }

    var convertedTitle: String? {
        guard case .ready(_, let suggestion) = titlePreview else { return nil }
        return editedTitle ?? suggestion
    }

    var link = "" {
        didSet {
            guard usesLink else { return }
            let validated = TorrentAddSource.link(link)
            if TorrentAddSource.link(oldValue) != validated {
                resetTitlePreview(original: validated?.previewName)
            }
        }
    }
    var usesFile: Bool { choice == .file }
    var usesLink: Bool { choice == .link }
    var hasInvalidLink: Bool {
        usesLink && !link.isEmpty && TorrentAddSource.link(link) == nil
    }

    var fileName: String? {
        guard case .file(let name, _) = file else { return nil }
        return name
    }

    var canEdit: Bool { matchesScope() && !isRunning && !requiresQueueCheck }

    var validCustomPath: Bool {
        guard let defaultLocation else { return false }
        return TorrentStoragePath.isCompatible(defaultLocation, with: path)
    }

    var canSubmit: Bool {
        canEdit && !isReadingFile && source != nil && (!usesCustomLocation || validCustomPath)
    }

    private var source: TorrentAddSource? {
        switch choice {
        case .file: file
        case .link: TorrentAddSource.link(link)
        case nil: nil
        }
    }

    init(
        scope: TorrentTransferActions.Scope,
        queue: TorrentQueueModel,
        matchesScope: @escaping () -> Bool,
        submit: @escaping (TorrentAddSource, String?) async throws -> TorrentAddOutcome,
        snapshot: @escaping () async throws -> TorrentSnapshot,
        readDefault: @escaping () async throws -> String,
        readFolders: @escaping (String) async throws -> [String],
        suggestTitle: @escaping (String) async throws -> String? = { try await TorrentTitleSuggestion.suggest(for: $0) }
    ) {
        self.scope = scope
        self.queue = queue
        self.matchesScope = matchesScope
        send = submit
        self.snapshot = snapshot
        self.readDefault = readDefault
        self.readFolders = readFolders
        self.suggestTitle = suggestTitle
    }

    func selectLink() {
        guard canEdit, !isReadingFile else { return }
        let wasUsingFile = usesFile
        choice = .link
        if wasUsingFile, file != nil { resetTitlePreview(original: source?.previewName) }
        file = nil
        fileProblem = nil
        feedback = nil
    }

    func selectFile() {
        guard canEdit, !isReadingFile else { return }
        let hadLink = usesLink && source != nil
        choice = .file
        if hadLink { resetTitlePreview(original: nil) }
        link = ""
        feedback = nil
    }

    func setFile(name: String, data: Data) {
        guard canEdit, usesFile else { return }
        let selected = TorrentAddSource.file(name: name, data: data)
        updateFile(selected.validated)
        if data.isEmpty {
            fileProblem = String(localized: "The selected file is empty.")
        } else if data.count > TorrentAddSource.maximumFileSize {
            fileProblem = String(localized: "Choose a .torrent file of 8 MiB or less.")
        } else {
            fileProblem = file == nil ? String(localized: "Choose a .torrent file.") : nil
        }
    }

    func fileImportFailed() {
        guard canEdit, usesFile else { return }
        updateFile(nil)
        fileProblem = String(localized: "Could not read the selected file.")
    }

    func importFile(_ url: URL) async {
        guard canEdit, usesFile, !isReadingFile else { return }
        fileProblem = nil
        isReadingFile = true
        defer { isReadingFile = false }

        let read = Task.detached(priority: .userInitiated) {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
            }

            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = TorrentAddSource.maximumFileSize + 1
            var data = Data()
            while data.count < limit {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: min(limit - data.count, 64 * 1024)),
                      !chunk.isEmpty else { break }
                data.append(chunk)
            }
            return data
        }

        do {
            let data = try await withTaskCancellationHandler {
                try await read.value
            } onCancel: {
                read.cancel()
            }
            try checkCurrent()
            setFile(name: url.lastPathComponent, data: data)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { fileImportFailed() }
        }
    }

    private func updateFile(_ selected: TorrentAddSource?) {
        guard file != selected else { return }
        file = selected
        resetTitlePreview(original: selected?.previewName)
    }

    private func resetTitlePreview(original: String?) {
        guard !isTitlePreviewClosed else { return }
        usesOriginalTitle = false
        editedTitle = nil
        titlePreview = original.map { .preparing(original: $0) } ?? .waitingForName
        titlePreviewRequest = UUID()
    }

    func chooseOriginalTitle(_ original: Bool) {
        guard canEdit, hasTitleSource, !isTitlePreviewClosed else { return }
        usesOriginalTitle = original
    }

    func editConvertedTitle(_ title: String) {
        guard canEdit, !isTitlePreviewClosed, !usesOriginalTitle,
              case .ready(_, let suggestion?) = titlePreview else { return }
        editedTitle = suggestion.utf8.elementsEqual(title.utf8) ? nil : title
    }

    func prepareTitlePreview(for request: UUID) async {
        guard canPublishTitlePreview(request),
              case .preparing(let original) = titlePreview else { return }
        let converted: String?
        do {
            if case .magnet = source {
                try await Task.sleep(for: .milliseconds(300))
            }
            guard canPublishTitlePreview(request) else { return }
            converted = try await suggestTitle(original)
        } catch is CancellationError {
            return
        } catch {
            converted = nil
        }
        guard canPublishTitlePreview(request) else { return }
        titlePreview = .ready(original: original, converted: converted)
        if converted == nil { usesOriginalTitle = true }
    }

    private func canPublishTitlePreview(_ request: UUID) -> Bool {
        !Task.isCancelled && !isTitlePreviewClosed && request == titlePreviewRequest && matchesScope()
    }

    func cancelTitlePreview() {
        isTitlePreviewClosed = true
        titlePreviewRequest = UUID()
    }

    private var newTitle: NewTorrentTitle {
        if usesOriginalTitle { return .original }
        if let editedTitle {
            let title = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? .original : .edited(title)
        }
        if case .ready(let original, let converted) = titlePreview {
            return .converted(original: original, suggestion: converted)
        }
        return .converted(original: nil, suggestion: nil)
    }

    func chooseCustomLocation(_ custom: Bool) {
        guard canEdit else { return }
        usesCustomLocation = custom
        resetBrowse()
    }

    func editPath(_ path: String) {
        guard canEdit else { return }
        hasEditedPath = true
        self.path = path
        resetBrowse()
    }

    func loadDefault() async {
        guard canEdit, !isLoadingDefault else { return }
        isLoadingDefault = true
        defaultLookupFailed = false
        defer { isLoadingDefault = false }

        do {
            let location = try await whenReady(readDefault)
            try checkCurrent()
            guard TorrentStoragePath.matches(location, location) else {
                defaultLookupFailed = true
                return
            }
            defaultLocation = location
            if !hasEditedPath { path = location }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, matchesScope() { defaultLookupFailed = true }
        }
    }

    func browse() async {
        guard canEdit, usesCustomLocation, validCustomPath, !isBrowsing else { return }
        resetBrowse()
        let request = folderRequest
        isBrowsing = true
        defer {
            if request == folderRequest { isBrowsing = false }
        }
        do {
            let location = path
            let found = try await whenReady(checkRequest: {
                guard request == folderRequest, canEdit else { throw CancellationError() }
            }) {
                try await readFolders(location)
            }
            folders = found
            browseCompleted = true
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, request == folderRequest, canEdit { browseFailed = true }
        }
    }

    private func resetBrowse() {
        folderRequest = UUID()
        folders = []
        browseFailed = false
        browseCompleted = false
        isBrowsing = false
    }

    func submit() async -> QueueNotice? {
        guard canSubmit, let source else { return nil }
        let downloadLocation = usesCustomLocation ? path : nil
        let title = newTitle
        feedback = nil
        isRunning = true
        defer { isRunning = false }

        do {
            let outcome = try await whenReady {
                try await send(source, downloadLocation)
            }
            switch outcome {
            case .added(let id):
                try checkCurrent()
                queue.registerNewTitle(title, id: id, scope: scope)
                return try await refresh(addedID: id)
            case .duplicate:
                feedback = String(localized: "This torrent is already in Deluge or is being added.")
            case .unsent(let message):
                feedback = String(localized: "Torrent add unsent. \(message)")
            case .rejected(let message):
                feedback = String(localized: "Torrent add rejected. \(message)")
            case .unconfirmed:
                markUnconfirmed()
            }
        } catch ConnectionStore.StoreError.busy {
            if !Task.isCancelled, matchesScope() {
                feedback = String(localized: "Torrent add unsent. Deluge remained busy.")
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, matchesScope() { markUnconfirmed() }
        }
        return nil
    }

    func checkQueue() async -> QueueNotice? {
        guard requiresQueueCheck, matchesScope(), !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }

        do {
            return try await refresh(addedID: nil)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, matchesScope() {
                feedback = String(localized: "Add outcome unconfirmed. Could not refresh the queue.")
            }
        }
        return nil
    }

    private func refresh(addedID: String?) async throws -> QueueNotice? {
        do {
            try checkCurrent()
            let loaded = try await snapshot()
            try checkCurrent()
            guard queue.applyTransferSnapshot(loaded, scope: scope) else { return nil }
            guard let addedID else {
                queue.filter = .all
                return .unconfirmed
            }
            guard let torrent = loaded.torrents.first(where: {
                $0.id.caseInsensitiveCompare(addedID) == .orderedSame
            }) else {
                queue.filter = .all
                return .refreshing
            }
            if queue.filter != .all,
               torrent.state.caseInsensitiveCompare(queue.filter.rawValue) != .orderedSame {
                queue.filter = .all
            }
            return .added
        } catch {
            try checkCurrent()
            guard addedID != nil else { throw error }
            queue.filter = .all
            return .refreshing
        }
    }

    private func markUnconfirmed() {
        requiresQueueCheck = true
        feedback = String(localized: "Add outcome unconfirmed")
    }

    private func checkCurrent() throws {
        try Task.checkCancellation()
        guard matchesScope() else { throw CancellationError() }
    }

    private func whenReady<Value>(
        checkRequest: () throws -> Void = {},
        _ perform: () async throws -> Value
    ) async throws -> Value {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(13)
        while true {
            try checkCurrent()
            try checkRequest()
            guard clock.now < deadline else { throw ConnectionStore.StoreError.busy }
            do {
                let value = try await perform()
                try checkCurrent()
                try checkRequest()
                return value
            } catch ConnectionStore.StoreError.busy {
                try checkCurrent()
                try checkRequest()
                try await clock.sleep(until: min(deadline, clock.now + .milliseconds(150)))
            }
        }
    }
}
