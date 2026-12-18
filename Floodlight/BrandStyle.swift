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
    var destructive: Color { adaptive(0xB51830, 0xFF97A5) }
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
    var status: ConnectionStore.Status = .unconfigured

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }

    var body: some View {
        Group {
            if let serverName {
                profileHeader(Text(serverName))
            } else if status == .storageUnavailable {
                profileHeader(Text("Saved server"))
            } else {
                wordmark
                    .accessibilityValue("No server")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background)
    }

    @ViewBuilder
    private func profileHeader(_ name: Text) -> some View {
        if typeSize.isAccessibilitySize {
            stackedHeader(name)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    wordmark

                    identity(name)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 16)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                stackedHeader(name)
            }
        }
    }

    private func stackedHeader(_ name: Text) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            wordmark
            identity(name)
        }
    }

    private var wordmark: some View {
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
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("brand-wordmark")
    }

    private func identity(_ name: Text) -> some View {
        HStack(spacing: 8) {
            name
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(Text(status.title))
        .accessibilityIdentifier("brand-server-status")
    }

    private var statusColor: Color {
        switch status {
        case .connected: palette.connected
        case .failed, .storageUnavailable: palette.paused
        case .saved, .unconfigured: palette.secondaryText
        }
    }
}

#Preview("Long server name") {
    BrandHeader(
        serverName: "Shore Tower Media and Archival Server",
        status: .connected
    )
    .dynamicTypeSize(.accessibility2)
    .preferredColorScheme(.dark)
}
