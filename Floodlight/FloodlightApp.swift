import SwiftUI

@main
struct FloodlightApp: App {
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var connection = makeConnection()

    var body: some Scene {
        WindowGroup {
            AppShell(appearance: $appearance, connection: connection)
                .preferredColorScheme(appearance.colorScheme)
        }
    }

    private static func makeConnection() -> ConnectionStore {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--server-ui-saved") || arguments.contains("--server-ui-empty") {
            var saved: SavedConnection?
            if arguments.contains("--server-ui-saved") {
                saved = SavedConnection(
                    endpoint: try! DelugeEndpoint("https://studio.example.test:8112/deluge"),
                    fingerprint: nil,
                    password: "test-password",
                    name: "Studio Deluge"
                )
            }
            var failFirstRead = arguments.contains("--server-ui-fail-first-read")
            return ConnectionStore(
                friendlyTitles: TorrentTitleStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString)),
                profileStorage: .init(
                    read: {
                        if failFirstRead {
                            failFirstRead = false
                            throw ConnectionStore.StoreError.keychain
                        }
                        return saved
                    },
                    write: { saved = $0 },
                    delete: { saved = nil }
                )
            )
        }
        #endif
        return ConnectionStore()
    }
}

enum Appearance: String, CaseIterable {
    case system
    case light
    case dark

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
