import SwiftUI

enum InspectorJSONPath: Hashable {
    case key(String)
    case index(Int)
}

struct InspectorJSONView: View {
    @Environment(\.colorScheme) private var scheme

    let value: TorrentJSON
    let path: [InspectorJSONPath]
    let presentation: InspectorPresentation

    private let pageSize = 100

    var body: some View {
        switch value {
        case .object(let object):
            let keys = object.keys.sorted()
            children(count: keys.count) { index in
                let key = keys[index]
                if let value = object[key] {
                    row(key, value: value, childPath: path + [.key(key)])
                }
            }
        case .array(let array):
            children(count: array.count) { index in
                row("[\(index)]", value: array[index], childPath: path + [.index(index)])
            }
        default:
            EmptyView()
        }
    }

    private func children<Row: View>(count: Int, @ViewBuilder row: @escaping (Int) -> Row) -> some View {
        let palette = BrandPalette(scheme: scheme)
        let page = min(presentation.jsonPages[path, default: 0], max(0, (count - 1) / pageSize))
        let start = page * pageSize
        let end = min(start + pageSize, count)

        return VStack(alignment: .leading, spacing: 0) {
            if count > pageSize {
                Text("Showing \(start + 1)–\(end) of \(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
            }

            ForEach(start..<end, id: \.self) { index in
                if index > start {
                    Divider()
                }
                row(index)
            }

            if count > pageSize {
                InspectorPageButtons(previous: page > 0, next: end < count, label: "fields") { offset in
                    presentation.jsonPages[path] = page + offset
                }
                .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: .rect(cornerRadius: 12))
    }

    private enum Display {
        case scalar(String)
        case children(String)
    }

    private func display(_ value: TorrentJSON) -> Display {
        switch value {
        case .string(let string): .scalar(String(reflecting: string))
        case .integer(let number): .scalar(String(number))
        case .number(let number): .scalar(String(number))
        case .bool(let flag): .scalar(flag ? "true" : "false")
        case .null: .scalar("null")
        case .array(let array): array.isEmpty ? .scalar("[]") : .children("\(array.count) items")
        case .object(let object): object.isEmpty ? .scalar("{}") : .children("\(object.count) fields")
        }
    }

    @ViewBuilder
    private func row(_ name: String, value: TorrentJSON, childPath: [InspectorJSONPath]) -> some View {
        let palette = BrandPalette(scheme: scheme)

        switch display(value) {
        case .scalar(let text):
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .accessibilityElement(children: .combine)
        case .children(let label):
            let expanded = presentation.expandedJSON.contains(childPath)
            Button {
                if expanded {
                    presentation.expandedJSON.remove(childPath)
                } else {
                    presentation.expandedJSON.insert(childPath)
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.subheadline.weight(.semibold))
                        Text(label).font(.caption).foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                InspectorJSONView(value: value, path: childPath, presentation: presentation)
                    .padding(.leading, childPath.count < 4 ? 10 : 0)
            }
        }
    }
}
