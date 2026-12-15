import SwiftUI

struct BrandPalette {
    let scheme: ColorScheme

    var background: Color { adaptive(0xF7F8FA, 0x141921) }
    var surface: Color { adaptive(0xFFFFFF, 0x1C232E) }
    var primaryText: Color { adaptive(0x152333, 0xEEF3FA) }
    var secondaryText: Color { adaptive(0x576779, 0xAEBACD) }
    var border: Color { adaptive(0xDDE4EC, 0x323D4D) }
    var selectedControl: Color { adaptive(0xE9EFF5, 0x2A3646) }
    var accent: Color { adaptive(0x235677, 0x9AD2F0) }
    var connected: Color { adaptive(0x257054, 0x89D8AD) }
    var paused: Color { adaptive(0x85580E, 0xFFCF8C) }
    var summary: Color { adaptive(0x162940, 0x222F43) }
    var summaryText: Color { adaptive(0xFFFFFF, 0xF6F8FC) }
    var summaryLabel: Color { adaptive(0xBACAE0, 0xBDCCE0) }
    var badge: Color { adaptive(0x162940, 0x314860) }
    var badgeEdge: Color { scheme == .dark ? Color(hex: 0x5C748F) : .clear }
    var action: Color { Color(hex: 0xDCEA9B) }
    var actionText: Color { Color(hex: 0x21190E) }

    private func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(hex: scheme == .dark ? dark : light)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

struct BrandHeader: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var serverName: String?
    var status: LocalizedStringKey = "No server"
    var isConnected = false

    var body: some View {
        let palette = BrandPalette(scheme: scheme)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 16))

        layout {
            HStack(spacing: 8) {
                Image("ShoreBeam")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 19, height: 19)
                    .frame(width: 24, height: 24)
                    .background(palette.badge, in: .rect(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(palette.badgeEdge, lineWidth: 1)
                    }
                    .accessibilityHidden(true)

                Text("Floodlight")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
            }
            .layoutPriority(1)

            Label {
                VStack(alignment: .leading, spacing: 2) {
                    if let serverName {
                        Text(serverName)
                            .fontWeight(.semibold)
                    }
                    Text(status)
                }
            } icon: {
                Circle()
                    .fill(isConnected ? palette.connected : palette.secondaryText)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .foregroundStyle(palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background)
    }
}

#Preview("Long server name") {
    BrandHeader(
        serverName: "Shore Tower Media and Archival Server",
        status: "Connected over the local network"
    )
    .dynamicTypeSize(.accessibility2)
    .preferredColorScheme(.dark)
}
