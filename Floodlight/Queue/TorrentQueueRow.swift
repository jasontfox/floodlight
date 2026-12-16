import SwiftUI

struct TorrentQueueRow: View {
    let torrent: TorrentStatus
    let displayTitle: String?
    let palette: BrandPalette

    private var stateColor: Color {
        switch torrent.state.lowercased() {
        case "downloading": palette.accent
        case "seeding": palette.connected
        case "paused": palette.paused
        default: palette.secondaryText
        }
    }

    private var fractionComplete: Double {
        min(max(torrent.progress / 100, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayTitle ?? torrent.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    stateAndProgress
                    Spacer(minLength: 0)
                    ratesAndETA
                }

                VStack(alignment: .leading, spacing: 4) {
                    stateAndProgress
                    ratesAndETA
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)

            if fractionComplete < 1 {
                GeometryReader { geometry in
                    Capsule()
                        .fill(stateColor)
                        .frame(width: geometry.size.width * fractionComplete, alignment: .leading)
                }
                .frame(height: 4)
                .background(palette.selectedControl, in: .capsule)
                .padding(.top, 2)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stateAndProgress: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                state
                progress
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 4) {
                state
                progress
            }
        }
    }

    private var state: some View {
        Label {
            Text(torrent.state)
        } icon: {
            Circle()
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
        .foregroundStyle(stateColor)
    }

    private var progress: some View {
        Text(fractionComplete, format: .percent.precision(.fractionLength(0...1)))
    }

    private var ratesAndETA: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { rateDetails }
                .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 3) { rateDetails }
        }
    }

    @ViewBuilder
    private var rateDetails: some View {
        Label(QueueFormatting.rate(torrent.downloadRate), systemImage: "arrow.down")
            .accessibilityLabel("Download \(QueueFormatting.rate(torrent.downloadRate))")
        Label(QueueFormatting.rate(torrent.uploadRate), systemImage: "arrow.up")
            .accessibilityLabel("Upload \(QueueFormatting.rate(torrent.uploadRate))")
        if let eta = torrent.eta {
            Text(QueueFormatting.eta(eta))
        }
    }
}

enum QueueFormatting {
    static func rate(_ bytes: Int?) -> String {
        guard let bytes else { return "—" }
        guard bytes > 0 else { return "0 B/s" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        return "\(formatter.string(fromByteCount: Int64(bytes)))/s"
    }

    static func eta(_ seconds: Int) -> String {
        let duration = Duration.seconds(seconds).formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        )
        return "\(duration) left"
    }
}
