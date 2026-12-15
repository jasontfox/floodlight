import SwiftUI

struct InspectorFilesView: View {
    @Environment(\.colorScheme) private var scheme

    let files: [InspectorFile]
    let presentation: InspectorPresentation

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(files) { file in
                if file.id != files.first?.id {
                    Divider()
                }
                InspectorFileRow(file: file, presentation: presentation, depth: 0)
            }
        }
        .background(BrandPalette(scheme: scheme).surface, in: .rect(cornerRadius: 12))
        .accessibilityIdentifier("inspector-files")
    }
}

private struct InspectorFileRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    let file: InspectorFile
    let presentation: InspectorPresentation
    let depth: Int

    var body: some View {
        let palette = BrandPalette(scheme: scheme)
        let expanded = presentation.expandedFiles.contains(file.id)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded {
                    presentation.expandedFiles.remove(file.id)
                } else {
                    presentation.expandedFiles.insert(file.id)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: file.children == nil ? "doc" : "folder")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    fileLabel
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
                .padding(.leading, CGFloat(min(depth, 3)) * 10)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Collapse" : "Expand")

            if expanded {
                if let children = file.children, !children.isEmpty {
                    ForEach(children) { child in
                        Divider()
                        InspectorFileRow(file: child, presentation: presentation, depth: depth + 1)
                    }
                } else {
                    InspectorFieldsView(fields: [
                        .init(id: "file-path", label: "Path", value: file.path),
                        .init(id: "file-index", label: "File index", value: file.index?.formatted() ?? InspectorFormat.unavailable),
                        .init(id: "file-offset", label: "Byte offset", value: file.offset?.formatted() ?? InspectorFormat.unavailable),
                        .init(id: "file-original-path", label: "Original path", value: file.originalPath ?? InspectorFormat.unavailable)
                    ])
                    .padding([.horizontal, .bottom], 8)
                }
            }
        }
    }

    private var fileLabel: some View {
        let palette = BrandPalette(scheme: scheme)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        let size = InspectorFormat.bytes(file.size)
        let priority = InspectorFormat.priority(file.priority, isDirectory: file.children != nil)

        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(size) · \(priority)")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Size \(size), priority \(priority)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(InspectorFormat.percent(file.progress))
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryText)
                .accessibilityLabel("Progress")
                .accessibilityValue(InspectorFormat.percent(file.progress))
        }
    }
}

struct InspectorPiecesView: View {
    @Environment(\.colorScheme) private var scheme

    let pieces: [Int]
    let presentation: InspectorPresentation
    private let pageSize = 128

    var body: some View {
        let palette = BrandPalette(scheme: scheme)
        let page = min(presentation.piecePage, (pieces.count - 1) / pageSize)
        let start = page * pageSize
        let states = pieces[start..<min(start + pageSize, pieces.count)]
        let counts = states.reduce(into: [PieceState: Int]()) { counts, code in
            counts[PieceState(code: code), default: 0] += 1
        }

        VStack(alignment: .leading, spacing: 10) {
            Text("Pieces \(start + 1)–\(states.endIndex) of \(pieces.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inspector-piece-range")

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 10, maximum: 16), spacing: 3)], spacing: 3) {
                ForEach(states.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(PieceState(code: pieces[index]).color(palette))
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(PieceState.allCases, id: \.self) { state in
                    Label {
                        Text("\(state.title) · \(counts[state, default: 0])")
                            .font(.caption.monospacedDigit())
                    } icon: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(state.color(palette))
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Piece states in this range")

            if pieces.count > pageSize {
                InspectorPageButtons(
                    previous: page > 0, next: states.endIndex < pieces.count, label: "piece range"
                ) { offset in
                    presentation.piecePage = page + offset
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: .rect(cornerRadius: 12))
    }

    private enum PieceState: CaseIterable {
        case missing, available, downloading, complete, unknown

        init(code: Int) {
            switch code {
            case 0: self = .missing
            case 1: self = .available
            case 2: self = .downloading
            case 3: self = .complete
            default: self = .unknown
            }
        }

        var title: String {
            switch self {
            case .missing: "Missing"
            case .available: "Available"
            case .downloading: "Downloading"
            case .complete: "Complete"
            case .unknown: "Unknown"
            }
        }

        func color(_ palette: BrandPalette) -> Color {
            switch self {
            case .missing: palette.selectedControl
            case .available: palette.accent
            case .downloading: palette.paused
            case .complete: palette.connected
            case .unknown: palette.secondaryText
            }
        }
    }
}

struct InspectorPageButtons: View {
    let previous: Bool
    let next: Bool
    let label: String
    let step: (Int) -> Void

    var body: some View {
        HStack {
            pageButton("Previous", symbol: "chevron.backward", step: -1)
                .disabled(!previous)
            Spacer()
            pageButton("Next", symbol: "chevron.forward", step: 1)
                .disabled(!next)
        }
    }

    private func pageButton(_ title: String, symbol: String, step offset: Int) -> some View {
        Button {
            step(offset)
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title) \(label)")
    }
}
