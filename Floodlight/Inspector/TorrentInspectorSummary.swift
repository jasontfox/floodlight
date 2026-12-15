import SwiftUI

struct TorrentInspectorSummary: View {
    let model: TorrentInspectorModel
    let palette: BrandPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    state.fixedSize()
                    Spacer(minLength: 0)
                    progress.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    state
                    progress
                }
            }

            if let fraction = model.progress.map({ $0 / 100 }), (0...1).contains(fraction) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(palette.action)
                        .frame(width: geometry.size.width * fraction)
                }
                .frame(height: 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.summaryLabel.opacity(0.26), in: .capsule)
                .accessibilityHidden(true)
            }

            let transfer = model.rows(.overview)
            if let present = transfer.first(where: { $0.id == "total_done" })?.value,
               let wanted = transfer.first(where: { $0.id == "total_wanted" })?.value,
               present != InspectorFormat.unavailable, wanted != InspectorFormat.unavailable {
                Text("\(present) of \(wanted)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.summaryLabel)
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    figures
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) {
                    figures
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let message = model.summary.first(where: { $0.id == "message" })?.value,
               message != InspectorFormat.unavailable, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(palette.summaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.summary, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector-summary")
    }

    private var state: some View {
        Text(model.state)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.summaryText)
            .accessibilityIdentifier("inspector-state")
    }

    private var progress: some View {
        Text(InspectorFormat.percent(model.progress))
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(palette.summaryText)
            .accessibilityLabel("Progress")
            .accessibilityValue(InspectorFormat.percent(model.progress))
            .accessibilityIdentifier("inspector-progress")
    }

    @ViewBuilder
    private var figures: some View {
        ForEach(model.summary.filter { ["download_payload_rate", "upload_payload_rate", "eta"].contains($0.id) }) { field in
            VStack(alignment: .leading, spacing: 3) {
                Text(field.label)
                    .font(.caption)
                    .foregroundStyle(palette.summaryLabel)
                Text(field.value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.summaryText)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
