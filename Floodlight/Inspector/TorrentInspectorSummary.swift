import SwiftUI

struct TorrentInspectorSummary<Footer: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    let model: TorrentInspectorModel
    let palette: BrandPalette
    let footer: Footer

    init(model: TorrentInspectorModel, palette: BrandPalette, @ViewBuilder footer: () -> Footer) {
        self.model = model
        self.palette = palette
        self.footer = footer()
    }

    var body: some View {
        let summary = model.summary
        let amount = model.rows(.overview).first { $0.id == "total_done" }?.value
        let completion = InspectorCompletion(
            amount: amount == InspectorFormat.unavailable ? nil : amount,
            progress: model.progress
        )

        VStack(alignment: .leading, spacing: 10) {
            state

            if let fraction = completion.fraction {
                GeometryReader { geometry in
                    Capsule()
                        .fill(palette.action)
                        .frame(width: geometry.size.width * fraction)
                }
                .frame(height: 4)
                .background(palette.summaryLabel.opacity(0.26), in: .capsule)
                .accessibilityHidden(true)
            }

            if typeSize.isAccessibilitySize {
                stackedReadings(completion, fields: summary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        completionReading(completion)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        metrics(summary)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    stackedReadings(completion, fields: summary)
                }
            }

            if let message = InspectorFormat.summaryMessage(summary.first { $0.id == "message" }?.value) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(palette.summaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.summary, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inspector-summary")
    }

    private var state: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.state == "Paused" ? BrandPalette(scheme: .dark).paused : palette.action)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(model.state)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.summaryText)
        }
        .accessibilityIdentifier("inspector-state")
    }

    private func completionReading(_ completion: InspectorCompletion) -> some View {
        Text(completion.text)
            .font((typeSize.isAccessibilitySize ? Font.subheadline : .caption).weight(.semibold).monospacedDigit())
            .foregroundStyle(palette.summaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Progress")
            .accessibilityValue(completion.accessibilityValue)
            .accessibilityIdentifier("inspector-progress")
    }

    private func stackedReadings(_ completion: InspectorCompletion, fields: [InspectorField]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            completionReading(completion)
            ViewThatFits(in: .horizontal) {
                metrics(fields)
                    .fixedSize(horizontal: true, vertical: false)
                metrics(fields, font: .caption2)
                    .fixedSize(horizontal: true, vertical: false)
                metrics(fields)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func metrics(_ fields: [InspectorField], font: Font = .caption) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            metric("Download speed", icon: "arrow.down", field: fields.first { $0.id == "download_payload_rate" })
            metric("Upload speed", icon: "arrow.up", field: fields.first { $0.id == "upload_payload_rate" })
            metric("Estimated time remaining", icon: "clock", field: fields.first { $0.id == "eta" })
        }
        .font(font)
    }

    private func metric(_ title: LocalizedStringKey, icon: String, field: InspectorField?) -> some View {
        let reading = field?.value ?? InspectorFormat.unavailable
        let hiddenReading = reading == InspectorFormat.unavailable || reading == "No estimate"
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: icon)
                .foregroundStyle(palette.summaryLabel)
            Text(hiddenReading ? InspectorFormat.unavailableReading : reading)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(palette.summaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(field?.spokenValue ?? InspectorFormat.unavailable)
    }
}

extension TorrentInspectorSummary where Footer == EmptyView {
    init(model: TorrentInspectorModel, palette: BrandPalette) {
        self.init(model: model, palette: palette) { EmptyView() }
    }
}
