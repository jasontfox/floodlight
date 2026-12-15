import SwiftUI

@main
struct FloodlightApp: App {
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var connection = ConnectionStore()

    var body: some Scene {
        WindowGroup {
            AppShell(appearance: $appearance, connection: connection)
                .preferredColorScheme(appearance.colorScheme)
        }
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
