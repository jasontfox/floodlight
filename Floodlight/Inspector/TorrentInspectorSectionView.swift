import SwiftUI

@Observable
final class InspectorPresentation {
    var moreSection: InspectorSection?
    var expandedFiles: Set<String> = []
    var piecePage = 0
    var expandedJSON: Set<[InspectorJSONPath]> = []
    var jsonPages: [[InspectorJSONPath]: Int] = [:]
}

struct TorrentInspectorMoreView: View {
    @Environment(\.colorScheme) private var scheme

    let model: TorrentInspectorModel
    let presentation: InspectorPresentation

    let storageControls: TorrentStorageControls
    let commandInProgress: Bool
    let showOriginalName: () -> Void

    private let sections: [InspectorSection] = [.metadata, .storage, .trackers, .pieces, .additional]

    var body: some View {
        let palette = BrandPalette(scheme: scheme)

        VStack(alignment: .leading, spacing: 10) {
            ForEach(sections, id: \.self) { section in
                let expanded = presentation.moreSection == section
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        presentation.moreSection = expanded ? nil : section
                        if !expanded {
                            if section == .additional {
                                model.discover(section)
                            } else if section.refreshesWithMore {
                                model.refresh(section)
                            }
                        }
                    } label: {
                        HStack {
                            Text(section.title)
                                .font(.headline)
                            Spacer(minLength: 12)
                            Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(palette.surface, in: .rect(cornerRadius: 10))
                        .contentShape(.rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("inspector-section-\(section.id)")

                    if expanded {
                        if section == .storage {
                            storageControls.disabled(commandInProgress)
                        }
                        if section == .metadata {
                            Button(action: showOriginalName) {
                                Text("Original name")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(palette.accent)
                            .disabled(commandInProgress)
                            .accessibilityIdentifier("inspector-original-name")
                        }
                        TorrentInspectorSectionView(
                            model: model, presentation: presentation, section: section
                        )
                        .disabled(commandInProgress)
                    }
                }
            }
        }
    }
}

struct TorrentInspectorSectionView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    let model: TorrentInspectorModel
    let presentation: InspectorPresentation
    let section: InspectorSection
    var draft: TorrentOptionDraft?
    var canEditOptions = false
    var editOption: (TorrentOptionDraft.Editor) -> Void = { _ in }
    var stageOption: (TorrentJSON, TorrentOptionDraft.Editor) -> Void = { _, _ in }
    var keepOption: (TorrentOption) -> Void = { _ in }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch section {
            case .overview:
                loadStatus(section)
                if model.hasLoaded(section) {
                    InspectorFieldsView(fields: model.rows(section))
                }
            case .storage:
                loadStatus(.overview)
                if model.hasLoaded(.overview) {
                    InspectorFieldsView(fields: model.rows(section).filter { $0.id != "download_location" })
                }
            case .options:
                loadStatus(.overview)
                if model.hasLoaded(.overview) {
                    optionGroups
                }
            case .metadata:
                if model.hasLoaded(.overview) {
                    InspectorFieldsView(
                        fields: [.init(id: "hash", label: "Info hash", value: model.hash)] + model.rows(section)
                    )
                } else {
                    loadStatus(.overview)
                }
                loadStatus(section)
                if let magnet = model.magnet {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Magnet link")
                            .font(.headline)
                        Text(magnet)
                            .font(.footnote)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("inspector-magnet")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(palette.surface, in: .rect(cornerRadius: 12))
                } else if model.hasLoaded(section) {
                    notice("Magnet link unavailable", id: "inspector-magnet-unavailable")
                }
            case .files:
                loadStatus(section)
                if model.hasLoaded(section) {
                    if model.files.isEmpty {
                        notice(
                            model.isWaitingForMetadata ? InspectorFormat.waitingForMetadata : "No files",
                            id: "inspector-empty-files"
                        )
                    } else {
                        InspectorFilesView(files: model.files, presentation: presentation)
                    }
                }
            case .trackers:
                InspectorFieldsView(fields: model.rows(section))
                loadStatus(section)
                if model.hasLoaded(section) {
                    if model.trackers.isEmpty {
                        notice("No trackers", id: "inspector-empty-trackers")
                    } else {
                        trackerList
                    }
                }
            case .peers:
                InspectorFieldsView(fields: model.rows(section))
                loadStatus(section)
                if model.hasLoaded(section) {
                    if model.peers.isEmpty {
                        notice("No connected peers", id: "inspector-empty-peers")
                    } else {
                        peerList
                    }
                }
            case .pieces:
                InspectorFieldsView(fields: model.rows(section))
                loadStatus(section)
                if model.hasLoaded(section) {
                    if let pieces = model.pieces, !pieces.isEmpty {
                        InspectorPiecesView(pieces: pieces, presentation: presentation)
                    } else {
                        notice(model.pieceMessage, id: "inspector-empty-pieces")
                    }
                }
            case .additional:
                if case .idle = model.loadState(section) {
                    action("Load Additional Fields", id: "inspector-load-additional") {
                        model.discover(section)
                    }
                } else {
                    loadStatus(section)
                }
                if let additional = model.additional {
                    if additional.isEmpty {
                        notice("No additional fields", id: "inspector-empty-additional")
                    } else {
                        InspectorJSONView(
                            value: .object(additional), path: [], presentation: presentation
                        )
                    }
                }
                if case .loaded = model.loadState(section) {
                    action("Refresh Additional Fields", id: "inspector-refresh-additional") {
                        model.refresh(section)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var optionGroups: some View {
        let groups = TorrentInspectorContent.optionGroups
        return VStack(alignment: .leading, spacing: 16) {
            if let reason = draft?.capabilityMessage {
                notice(reason, id: "inspector-options-unsupported")
            }
            ForEach(groups.indices, id: \.self) { index in
                let group = groups[index]
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 12)
                        .accessibilityAddTraits(.isHeader)
                    if let draft, group.fields.first?.key == TorrentOption.ratioRule.rawValue {
                        seedingRows(group.fields, draft: draft)
                    } else if let draft, group.fields.allSatisfy({ TorrentOption(rawValue: $0.key) != nil }) {
                        optionRows(group.fields, draft: draft)
                    } else {
                        InspectorFieldsView(fields: model.rows(group.fields))
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func optionRows(_ fields: [InspectorScalar], draft: TorrentOptionDraft) -> some View {
        optionCard {
            ForEach(fields, id: \.key) { field in
                if let option = TorrentOption(rawValue: field.key) {
                    if field.key != fields.first?.key { Divider() }
                    optionRow(option, field: field, draft: draft)
                }
            }
        }
    }

    private func optionCard(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
        .background(palette.surface, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.border)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func seedingRows(_ fields: [InspectorScalar], draft: TorrentOptionDraft) -> some View {
        optionCard {
            ratioRows(draft)
            Divider()
            if let superSeeding = fields.first(where: { $0.key == TorrentOption.superSeeding.rawValue }) {
                optionRow(.superSeeding, field: superSeeding, draft: draft)
            }
            Divider()
            readOnlyOption(String(localized: "Seed mode"), value: reportedBoolean("seed_mode"), key: "seed_mode")
        }
    }

    @ViewBuilder
    private func ratioRows(_ draft: TorrentOptionDraft) -> some View {
        let confirmed = model.confirmedValue(for: .ratioRule)
        let staged = draft.edits[.ratioRule]?.desired
        let rule = (staged ?? confirmed).flatMap(TorrentRatioRule.init(value:))
        let editor = canEditOptions ? confirmed.flatMap { draft.beginEdit(.ratioRule, confirmed: $0) } : nil
        let title = String(localized: "Stop at ratio")
        if let rule, let editor {
            optionSwitch(title, isOn: rule.enabled, staged: staged != nil, id: "inspector-field-stop_at_ratio") { enabled in
                stageOption(TorrentRatioRule(enabled: enabled, target: rule.target, remove: rule.remove).value, editor)
            }
        } else {
            readOnlyOption(title, value: rule.map { booleanLabel($0.enabled) } ?? reportedBoolean("stop_at_ratio"),
                           key: "stop_at_ratio", staged: staged != nil)
        }
        if let rule, rule.enabled {
            let target = TorrentRatioRule.display(rule.target, locale: locale)
            Divider()
            if let editor {
                Button { editOption(editor) } label: {
                    optionLabel(String(localized: "Target ratio"), value: target, staged: false, editable: true)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("inspector-field-stop_ratio")
            } else {
                readOnlyOption(String(localized: "Target ratio"), value: target, key: "stop_ratio")
            }
            Divider()
            if let editor {
                Menu {
                    Button("Pause") { setRatioAction(false, rule: rule, editor: editor) }
                        .accessibilityIdentifier("inspector-ratio-pause")
                    Button("Remove") { setRatioAction(true, rule: rule, editor: editor) }
                        .accessibilityIdentifier("inspector-ratio-remove")
                } label: {
                    optionLabel(String(localized: "At ratio"), value: ratioAction(rule.remove), staged: false, editable: true)
                }
                .accessibilityIdentifier("inspector-field-remove_at_ratio")
            } else {
                readOnlyOption(String(localized: "At ratio"), value: ratioAction(rule.remove), key: "remove_at_ratio")
            }
            optionNote(rule.remove ? "Deluge will remove this torrent at ratio \(target)." : "Deluge will pause this torrent at ratio \(target).")
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("inspector-ratio-preview")
        } else if rule == nil {
            if let target = model.reportedValue(for: "stop_ratio")?.inspectorNumber {
                Divider()
                readOnlyOption(String(localized: "Target ratio"), value: target.formatted(.number.locale(locale)), key: "stop_ratio")
            }
            if let remove = model.reportedValue(for: "remove_at_ratio")?.inspectorBool {
                Divider()
                readOnlyOption(String(localized: "At ratio"), value: ratioAction(remove), key: "remove_at_ratio")
            }
        }
        if confirmed == nil {
            optionNote("Deluge did not report a valid stop setting, target ratio, and action. The ratio rule is read-only.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("inspector-ratio-unavailable")
        }
        if let server = draft.conflicts[.ratioRule] {
            conflict(.ratioRule, server: server, draft: draft)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func setRatioAction(_ remove: Bool, rule: TorrentRatioRule, editor: TorrentOptionDraft.Editor) {
        stageOption(TorrentRatioRule(enabled: rule.enabled, target: rule.target, remove: remove).value, editor)
    }

    private func booleanLabel(_ value: Bool) -> String {
        value ? String(localized: "Yes") : String(localized: "No")
    }

    private func ratioAction(_ remove: Bool) -> String {
        remove ? String(localized: "Remove") : String(localized: "Pause")
    }

    private func reportedBoolean(_ key: String) -> String {
        model.reportedValue(for: key)?.inspectorBool.map(booleanLabel) ?? InspectorFormat.unavailable
    }

    private func readOnlyOption(_ title: String, value: String, key: String, staged: Bool = false) -> some View {
        optionLabel(title, value: value, staged: staged, editable: false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("inspector-field-\(key)")
    }

    private func optionRow(_ option: TorrentOption, field: InspectorScalar, draft: TorrentOptionDraft) -> some View {
        let confirmed = model.confirmedValue(for: option)
        let staged = draft.edits[option]?.desired
        let reported = option.isSwitch ? model.reportedSwitchValue(for: field) : model.reportedValue(for: field.key)
        let value = option.inspectorDisplay(staged ?? reported, locale: locale)
        let dependencySatisfied = model.optionDependencySatisfied(option)
        let editor = confirmed.flatMap { draft.beginEdit(option, confirmed: $0) }
        let showsUnsupportedValue = option.isSwitch
            ? reported != nil && confirmed?.inspectorBool == nil
            : reported?.inspectorNumber != nil && confirmed == nil
        let fieldID = "inspector-field-\(option.rawValue)"
        return VStack(alignment: .leading, spacing: 4) {
            if canEditOptions, dependencySatisfied, let editor {
                if option.isSwitch {
                    optionSwitch(option.title, isOn: editor.value.inspectorBool == true, staged: staged != nil, id: fieldID) {
                        stageOption(.bool($0), editor)
                    }
                } else {
                    Button {
                        editOption(editor)
                    } label: {
                        optionLabel(option.title, value: value, staged: staged != nil, editable: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(fieldID)
                }
            } else {
                optionLabel(option.title, value: value, staged: staged != nil, editable: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(fieldID)
            }
            if !dependencySatisfied {
                optionNote("Available after Deluge receives torrent metadata.")
                    .accessibilityIdentifier("inspector-option-metadata-\(option.rawValue)")
            }
            if let server = draft.conflicts[option] {
                conflict(option, server: server, draft: draft)
            } else if option == .superSeeding, confirmed == nil {
                optionNote("Deluge did not report a valid super seeding setting. This setting is read-only.")
            } else if dependencySatisfied, showsUnsupportedValue {
                optionNote("Unsupported for editing")
            }
        }
    }

    private func optionSwitch(_ label: String, isOn: Bool, staged: Bool, id: String, change: @escaping (Bool) -> Void) -> some View {
        let title = Text(label)
        let binding = Binding(get: { isOn }, set: { change($0) })
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return Button {
            binding.wrappedValue.toggle()
        } label: {
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    title
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if staged {
                        Text("Unsaved")
                            .font(.footnote)
                            .foregroundStyle(palette.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle(isOn: .constant(binding.wrappedValue)) { title }
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: binding) { title }
                .toggleStyle(.switch)
                .accessibilityHint(staged ? Text("Unsaved") : Text(""))
                .accessibilityIdentifier(id)
        }
    }

    private func optionNote(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }

    private func optionLabel(_ title: String, value: String, staged: Bool, editable: Bool) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(title)
                .foregroundStyle(palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                    Text(value)
                        .monospacedDigit()
                        .fontWeight(editable ? .semibold : .regular)
                        .foregroundStyle(editable ? palette.accent : palette.primaryText)
                        .accessibilityLabel(value.replacingOccurrences(of: "KiB/s", with: String(localized: "kibibytes per second")))
                    if staged {
                        Text("Unsaved")
                            .font(.footnote)
                            .foregroundStyle(palette.accent)
                    }
                }
                if editable {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func conflict(_ option: TorrentOption, server: TorrentJSON, draft: TorrentOptionDraft) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let serverValue = option.inspectorDisplay(server, locale: locale)
            Text("Deluge value: \(serverValue)")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .accessibilityLabel(Text("Deluge value: \(serverValue.replacingOccurrences(of: "KiB/s", with: String(localized: "kibibytes per second")))"))
            if option == .ratioRule, let staged = draft.edits[option]?.desired {
                Text("Your edit: \(option.inspectorDisplay(staged, locale: locale))")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            }
            InspectorActionPair(stack: typeSize.isAccessibilitySize) {
                action("Keep Edit", id: "inspector-option-keep-\(option.rawValue)") {
                    keepOption(option)
                }
                action("Use Server Value", id: "inspector-option-server-\(option.rawValue)") {
                    draft.useServerValue(option)
                }
            }
            .disabled(!canEditOptions || !draft.canReviewConflicts)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var trackerList: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(model.trackers) { tracker in
                InspectorFieldsView(fields: [
                    .init(id: "url", label: tracker.isCurrent ? "Current tracker" : "Tracker", value: tracker.url),
                    .init(id: "tier", label: "Tier", value: tracker.tier?.formatted() ?? InspectorFormat.unavailable)
                ])
            }
        }
        .accessibilityIdentifier("inspector-trackers")
    }

    private var peerList: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(model.peers) { peer in
                InspectorFieldsView(fields: [
                    .init(id: "endpoint", label: "Endpoint", value: peer.endpoint),
                    .init(id: "client", label: "Client", value: peer.client ?? InspectorFormat.unavailable),
                    .init(id: "country", label: "Country", value: peer.country ?? InspectorFormat.unavailable),
                    .init(id: "download", label: "Download", value: InspectorFormat.rate(peer.downloadRate)),
                    .init(id: "upload", label: "Upload", value: InspectorFormat.rate(peer.uploadRate)),
                    .init(id: "progress", label: "Progress", value: InspectorFormat.percent(peer.progress)),
                    .init(id: "seed", label: "Seed", value: peer.isSeed.map { $0 ? "Yes" : "No" } ?? InspectorFormat.unavailable)
                ])
            }
        }
        .accessibilityIdentifier("inspector-peers")
    }

    @ViewBuilder
    private func loadStatus(_ section: InspectorSection) -> some View {
        switch model.loadState(section) {
        case .idle, .loading:
            ProgressView("Loading…")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .frame(minHeight: 44)
                .accessibilityIdentifier("inspector-loading-\(section.id)")
        case .failed(let message):
            let hasData = model.hasLoaded(section)
            VStack(alignment: .leading, spacing: 6) {
                Text(hasData ? "Could not refresh. Showing last loaded details." : "Could not load details")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                action("Retry", id: "inspector-retry-\(section.id)") {
                    model.refresh(section)
                }
                .accessibilityLabel("Retry \(section.title)")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: .rect(cornerRadius: 12))
            .accessibilityIdentifier("inspector-error-\(section.id)")
        case .unsupported(let message):
            notice(message, id: "inspector-unsupported-\(section.id)")
        case .loaded:
            EmptyView()
        }
    }

    private func notice(_ message: String, id: String) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(palette.secondaryText)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: .rect(cornerRadius: 12))
            .accessibilityIdentifier(id)
    }

    private func action(_ label: LocalizedStringKey, id: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accent)
        .accessibilityIdentifier(id)
    }
}

struct InspectorFieldsView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    let fields: [InspectorField]

    var body: some View {
        let palette = BrandPalette(scheme: scheme)

        if !fields.isEmpty {
            VStack(spacing: 0) {
                ForEach(fields) { field in
                    if field.id != fields.first?.id {
                        Divider()
                    }

                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                    layout {
                        Text(field.label)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(field.value)
                            .foregroundStyle(palette.primaryText)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("inspector-field-\(field.id)")
                }
            }
            .background(palette.surface, in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(palette.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension InspectorSection {
    fileprivate var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .files: String(localized: "Files")
        case .trackers: String(localized: "Trackers")
        case .peers: String(localized: "Peers")
        case .metadata: String(localized: "Metadata")
        case .storage: String(localized: "Storage")
        case .options: String(localized: "Options")
        case .pieces: String(localized: "Pieces")
        case .additional: String(localized: "Additional Fields")
        }
    }

    fileprivate var id: String {
        switch self {
        case .overview: "overview"
        case .files: "files"
        case .trackers: "trackers"
        case .peers: "peers"
        case .metadata: "metadata"
        case .storage: "storage"
        case .options: "options"
        case .pieces: "pieces"
        case .additional: "additional"
        }
    }
}
