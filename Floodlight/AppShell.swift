import SwiftUI

struct AppShell: View {
    @Environment(\.colorScheme) private var scheme
    @State private var tab: Screen = .torrents
    @State private var selectedTorrent: InspectorSelection?
    @State private var queue: TorrentQueueModel
    @State private var transfers: TorrentTransferActions
    @Binding var appearance: Appearance
    let connection: ConnectionStore

    init(appearance: Binding<Appearance>, connection: ConnectionStore) {
        _appearance = appearance
        self.connection = connection

        let queue = TorrentQueueModel(friendlyTitles: connection.friendlyTitles, matchesLiveScope: { scope in
            connection.savedEndpoint?.baseURL == scope.endpoint && connection.profileRevision == scope.profileRevision
        })
        _queue = State(initialValue: queue)
        _transfers = State(initialValue: TorrentTransferActions(
            queue: queue,
            currentConnection: {
                connection.savedEndpoint.map {
                    TorrentTransferActions.Scope(endpoint: $0.baseURL, profileRevision: connection.profileRevision)
                }
            },
            submit: { command, id, endpoint, revision in
                try await connection.submitTransfer(command, id: id, endpoint: endpoint, profileRevision: revision)
            },
            submitRemoval: { choice, id, endpoint, revision in
                try await connection.removeTorrent(choice, id: id, endpoint: endpoint, profileRevision: revision)
            },
            submitStorage: { command, id, endpoint, revision in
                try await connection.submitStorage(command, id: id, endpoint: endpoint, profileRevision: revision)
            },
            readStorage: { id, endpoint, revision in
                try await connection.storageStatus(id: id, endpoint: endpoint, profileRevision: revision)
            },
            snapshot: { try await connection.snapshot() }
        ))
    }

    private enum Screen {
        case torrents
        case server
        case settings
    }

    private struct InspectorSelection: Hashable {
        let row: TorrentStatus
        let endpoint: URL
        let profileRevision: Int
        let transferObservation: TorrentTransferActions.TransferObservation?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.row.id == rhs.row.id && lhs.endpoint == rhs.endpoint && lhs.profileRevision == rhs.profileRevision
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(row.id)
            hasher.combine(endpoint)
            hasher.combine(profileRevision)
        }
    }

    private var palette: BrandPalette {
        BrandPalette(scheme: scheme)
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Torrents", systemImage: "list.bullet", value: .torrents) {
                frame {
                    NavigationStack {
                        TorrentQueueView(
                            connection: connection,
                            model: queue,
                            transfers: transfers,
                            isVisible: tab == .torrents && selectedTorrent == nil,
                            openServer: { tab = .server },
                            openTorrent: inspect
                        )
                        .toolbarVisibility(.hidden, for: .navigationBar)
                        .navigationDestination(item: $selectedTorrent) { selection in
                            TorrentInspectorView(
                                connection: connection,
                                torrent: selection.row,
                                endpoint: selection.endpoint,
                                profileRevision: selection.profileRevision,
                                transfers: transfers,
                                initialTransferObservation: selection.transferObservation,
                                isVisible: tab == .torrents,
                                didClose: { selectedTorrent = nil }
                            )
                            .toolbarVisibility(.hidden, for: .navigationBar)
                        }
                    }
                }
            }

            Tab("Server", systemImage: "server.rack", value: .server) {
                screen("Server", id: "server-title") {
                    ServerView(connection: connection)
                }
            }

            Tab("Settings", systemImage: "gearshape", value: .settings) {
                screen("Settings", id: "settings-title") {
                    appearancePicker
                    aboutSection
                }
            }
        }
        .tint(palette.accent)
        .onChange(of: transfers.removalObservation) { _, observation in
            guard let observation, let selection = selectedTorrent,
                  selection.row.id == observation.id,
                  selection.endpoint == observation.scope.endpoint,
                  selection.profileRevision == observation.scope.profileRevision,
                  transfers.matchesCurrentScope(observation.scope) else { return }
            selectedTorrent = nil
        }
        .onChange(of: connection.profileRevision) { _, revision in
            queue.setEndpoint(connection.savedEndpoint, profileRevision: revision)
            transfers.connectionDidChange()
            selectedTorrent = nil
        }
    }

    private func inspect(_ torrent: TorrentStatus) {
        guard let endpoint = connection.savedEndpoint else { return }
        selectedTorrent = InspectorSelection(
            row: torrent,
            endpoint: endpoint.baseURL,
            profileRevision: connection.profileRevision,
            transferObservation: transfers.observation(for: torrent.id)
        )
    }

    private func screen<Content: View>(
        _ title: LocalizedStringKey,
        id: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        frame {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(.title.bold())
                        .foregroundStyle(palette.primaryText)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(id)

                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    private func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            BrandHeader(
                serverName: connection.savedEndpoint?.host,
                status: LocalizedStringKey(connection.savedEndpoint == nil && connection.status == .unconfigured
                    ? "No server" : connection.status.title),
                isConnected: connection.status == .connected
            )

            content()
        }
        .background(palette.background.ignoresSafeArea())
        .toolbarBackground(palette.surface, for: .tabBar)
        .toolbarBackgroundVisibility(.visible, for: .tabBar)
    }

    private var appearancePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Appearance")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 2) {
                ForEach(Appearance.allCases, id: \.self) { option in
                    appearanceButton(option)
                }
            }
            .padding(4)
            .background(palette.surface, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(palette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Appearance")
            .accessibilityIdentifier("appearance-picker")
        }
    }

    private var aboutSection: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

        return VStack(alignment: .leading, spacing: 8) {
            Text("About")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 2) {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(version ?? "—")
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityIdentifier("about-version")
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)

                Divider()
                    .padding(.horizontal, 12)

                Link(destination: URL(string: "https://github.com/jasontfox/floodlight")!) {
                    Text("GitHub")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("about-github")
            }
            .padding(4)
            .background(palette.surface, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(palette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private func appearanceButton(_ option: Appearance) -> some View {
        let selected = appearance == option

        return Button {
            appearance = option
        } label: {
            HStack {
                Text(option.title)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .font(.body)
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(selected ? palette.selectedControl : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("appearance-\(option.rawValue)")
    }
}

#Preview("Unconfigured light") {
    AppShell(appearance: .constant(.system), connection: ConnectionStore())
        .preferredColorScheme(.light)
}

#Preview("Unconfigured dark") {
    AppShell(appearance: .constant(.system), connection: ConnectionStore())
        .preferredColorScheme(.dark)
}
