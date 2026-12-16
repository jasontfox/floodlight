import SwiftUI

struct TorrentQueueView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var addPresentation: AddPresentation?
    @State private var addNotice: AddNotice?

    let connection: ConnectionStore
    let model: TorrentQueueModel
    let transfers: TorrentTransferActions
    let isVisible: Bool
    let openServer: () -> Void
    let openTorrent: (TorrentStatus) -> Void

    private struct AddPresentation: Identifiable {
        let id = UUID()
        let model: TorrentAddModel
    }

    private struct AddNotice {
        let scope: TorrentTransferActions.Scope
        let notice: TorrentAddModel.QueueNotice
    }

    private struct PollingContext: Equatable {
        let endpoint: DelugeEndpoint?
        let profileRevision: Int
        let isVisible: Bool
        let scenePhase: ScenePhase
        let isTransferRunning: Bool
        let isAdding: Bool
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }

    var body: some View {
        let context = PollingContext(
            endpoint: connection.savedEndpoint,
            profileRevision: connection.profileRevision,
            isVisible: isVisible,
            scenePhase: scenePhase,
            isTransferRunning: transfers.isRunning,
            isAdding: addPresentation != nil
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                heading

                if let addNotice, addNotice.scope == currentScope {
                    statusCard(LocalizedStringKey(addNotice.notice.message), id: "queue-add-notice") {
                        Button("Dismiss") { self.addNotice = nil }
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("queue-add-notice-dismiss")
                    }
                }

                if model.titleSaveFailed, let currentScope, model.matches(currentScope) {
                    statusCard("Could not save the display title", id: "queue-title-save-error") {
                        Button("Dismiss", action: model.dismissTitleSaveFailure)
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("queue-title-save-error-dismiss")
                    }
                }

                if context.endpoint == nil {
                    statusCard(LocalizedStringKey(connection.status.title), id: "queue-setup") {
                        Text(connection.result ?? "Connect to Deluge Web to set up your server.")
                        serverButton("Set Up Server")
                    }
                } else if model.endpoint == context.endpoint && model.profileRevision == context.profileRevision, let snapshot = model.snapshot {
                    if let notice = transfers.removalNotice {
                        removalNotice(notice)
                    }

                    summary(snapshot)
                    filterControls

                    if let problem = model.problem, let lastUpdated = model.lastUpdated {
                        statusCard("Last updated", id: "queue-stale") {
                            Text(lastUpdated, format: .dateTime.hour().minute().second())
                                .monospacedDigit()
                                .accessibilityIdentifier("queue-last-updated")
                            problemDetails(problem)
                            if problem.requiresServer {
                                serverButton("Open Server")
                            }
                        }
                    }

                    torrentList
                } else if model.endpoint == context.endpoint && model.profileRevision == context.profileRevision, let problem = model.problem {
                    statusCard("Could not load torrents", id: "queue-error") {
                        problemDetails(problem)
                        serverButton("Open Server")
                    }
                } else {
                    ProgressView("Loading torrents…")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("queue-loading")
                }
            }
            .foregroundStyle(palette.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .sheet(item: $addPresentation) { presentation in
            TorrentAddView(model: presentation.model) { notice in
                guard addPresentation?.id == presentation.id, currentScope == presentation.model.scope else {
                    return
                }
                addNotice = AddNotice(scope: presentation.model.scope, notice: notice)
                addPresentation = nil
            }
        }
        .onChange(of: currentScope) { _, _ in
            addPresentation = nil
            addNotice = nil
        }
        .task(id: context) {
            await poll(context)
        }
    }

    private var currentScope: TorrentTransferActions.Scope? {
        connection.savedEndpoint.map {
            TorrentTransferActions.Scope(endpoint: $0.baseURL, profileRevision: connection.profileRevision)
        }
    }

    private var heading: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))

        return layout {
            Text("Torrents")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("torrents-title")

            if currentScope != nil {
                Button(action: openAdd) {
                    Label("Add Torrent", systemImage: "plus")
                        .frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .disabled(transfers.isRunning || addPresentation != nil)
                .accessibilityIdentifier("queue-add")
            }
        }
    }

    private func openAdd() {
        guard !transfers.isRunning, addPresentation == nil,
              let endpoint = connection.savedEndpoint, let scope = currentScope else { return }
        model.setEndpoint(endpoint, profileRevision: scope.profileRevision)
        model.invalidateRefresh()
        addNotice = nil
        addPresentation = AddPresentation(model: TorrentAddModel(
            scope: scope,
            queue: model,
            matchesScope: {
                connection.savedEndpoint?.baseURL == scope.endpoint
                    && connection.profileRevision == scope.profileRevision
            },
            submit: { source, location in
                try await connection.submitAdd(
                    source, downloadLocation: location, endpoint: scope.endpoint, profileRevision: scope.profileRevision
                )
            },
            snapshot: { try await connection.snapshot() },
            readDefault: {
                try await connection.addDefaultLocation(endpoint: scope.endpoint, profileRevision: scope.profileRevision)
            },
            readFolders: { path in
                try await connection.addFolders(in: path, endpoint: scope.endpoint, profileRevision: scope.profileRevision)
            }
        ))
    }

    private func poll(_ context: PollingContext) async {
        guard !Task.isCancelled, context.profileRevision == connection.profileRevision else { return }
        model.setEndpoint(context.endpoint, profileRevision: context.profileRevision)
        guard context.endpoint != nil, context.isVisible, context.scenePhase == .active,
              !context.isTransferRunning, !context.isAdding else { return }

        while !Task.isCancelled, !transfers.isRunning, addPresentation == nil,
              context.profileRevision == connection.profileRevision {
            let completed = await model.refresh { try await connection.snapshot() }
            if completed, model.problem?.requiresServer == true { return }
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
        }
    }

    private func removalNotice(_ notice: TorrentTransferActions.RemovalNotice) -> some View {
        let message: LocalizedStringKey = switch notice {
        case .deleteRequested: "Torrent removed. Deluge was asked to delete its files."
        case .deletionUnconfirmed: "Torrent is no longer in Deluge. File deletion is unconfirmed."
        }

        return statusCard(message, id: "queue-removal-notice") {
            Button {
                transfers.dismissRemovalNotice()
            } label: {
                Text("Dismiss")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                    .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("queue-removal-notice-dismiss")
        }
    }

    private func summary(_ snapshot: TorrentSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(snapshot.torrents.count) total")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(palette.summaryLabel)
                .accessibilityIdentifier("queue-count")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    transferFigure("Download", symbol: "arrow.down", rate: snapshot.downloadRate, id: "queue-download-rate")
                    transferFigure("Upload", symbol: "arrow.up", rate: snapshot.uploadRate, id: "queue-upload-rate")
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(palette.summaryLabel.opacity(0.28))
                                .frame(width: 1)
                                .accessibilityHidden(true)
                        }
                }

                VStack(alignment: .leading, spacing: 10) {
                    transferFigure("Download", symbol: "arrow.down", rate: snapshot.downloadRate, id: "queue-download-rate")
                    transferFigure("Upload", symbol: "arrow.up", rate: snapshot.uploadRate, id: "queue-upload-rate")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.summary, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue-summary")
    }

    private func transferFigure(
        _ title: LocalizedStringKey,
        symbol: String,
        rate: Int?,
        id: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label {
                Text(title)
                    .foregroundStyle(palette.summaryLabel)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(palette.action)
                    .accessibilityHidden(true)
            }
            .font(.caption)

            Text(QueueFormatting.rate(rate))
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(palette.summaryText)
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(TorrentFilter.allCases, id: \.self, content: filterButton)
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    filterButton(.all)
                    filterButton(.downloading)
                }
                HStack(spacing: 4) {
                    filterButton(.seeding)
                    filterButton(.paused)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(TorrentFilter.allCases, id: \.self, content: filterButton)
            }
        }
    }

    private func filterButton(_ filter: TorrentFilter) -> some View {
        let selected = model.filter == filter

        return Button {
            model.filter = filter
        } label: {
            Text(filter.rawValue)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? palette.primaryText : palette.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 44, minHeight: 44)
                .background(selected ? palette.selectedControl : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("queue-filter-\(filter.rawValue.lowercased())")
    }

    @ViewBuilder
    private var torrentList: some View {
        let torrents = model.visibleTorrents

        if model.torrents.isEmpty {
            statusCard("No torrents on this server.", id: "queue-empty-server") {}
        } else if torrents.isEmpty {
            statusCard("No torrents match this filter.", id: "queue-empty-filter") {}
        } else {
            LazyVStack(spacing: 0) {
                ForEach(torrents, id: \.id) { torrent in
                    if torrent.id != torrents.first?.id {
                        Rectangle()
                            .fill(palette.border)
                            .frame(height: 1)
                            .accessibilityHidden(true)
                    }
                    torrentRow(torrent)
                }
            }
            .background(palette.surface, in: .rect(cornerRadius: 14))
            .overlay { cardBorder }
        }
    }

    @ViewBuilder
    private func torrentRow(_ torrent: TorrentStatus) -> some View {
        let scope = model.endpoint.map {
            TorrentTransferActions.Scope(endpoint: $0.baseURL, profileRevision: model.profileRevision)
        }

        let displayTitle = scope.flatMap {
            connection.friendlyTitles.title(
                for: TorrentTitleStore.key(endpoint: $0.endpoint, id: torrent.id, original: torrent.name)
            )
        }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    openTorrent(torrent)
                } label: {
                    TorrentQueueRow(torrent: torrent, displayTitle: displayTitle, palette: palette)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("queue-row-\(torrent.id)")

                if let scope {
                    transferControls(torrent, scope: scope)
                }
            }

            if transfers.pendingID != torrent.id, transfers.requiresRemovalRefresh(for: torrent.id) {
                Text("Removal needs a refresh in Details")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("queue-removal-feedback-\(torrent.id)")
            } else if let scope, transfers.pendingID != torrent.id, transfers.feedback(for: torrent.id) != nil {
                transferControls(torrent, scope: scope).feedback
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    private func transferControls(_ torrent: TorrentStatus, scope: TorrentTransferActions.Scope) -> TorrentTransferControls {
        TorrentTransferControls(
            actions: transfers, id: torrent.id, name: torrent.name, state: torrent.state,
            scope: scope, palette: palette, isQueue: true
        )
    }

    private func statusCard<Details: View>(
        _ title: LocalizedStringKey,
        id: String,
        @ViewBuilder details: () -> Details
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(id)

            details()
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: .rect(cornerRadius: 14))
        .overlay { cardBorder }
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(palette.border, lineWidth: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func problemDetails(_ problem: QueueProblem) -> some View {
        Text(problem.message)
        if !problem.requiresServer {
            Text("Retrying automatically.")
        }
    }

    private func serverButton(_ title: LocalizedStringKey) -> some View {
        Button(action: openServer) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.actionText)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(palette.action, in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("server-status-shortcut")
    }
}
