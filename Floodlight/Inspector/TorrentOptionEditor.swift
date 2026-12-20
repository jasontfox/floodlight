import SwiftUI

extension TorrentOption {
    func inspectorDisplay(_ raw: TorrentJSON?, locale: Locale) -> String {
        guard let raw else { return InspectorFormat.unavailable }
        if self == .ratioRule, let rule = TorrentRatioRule(value: raw) {
            let target = TorrentRatioRule.display(rule.target, locale: locale)
            let action = rule.remove ? String(localized: "Remove") : String(localized: "Pause")
            return rule.enabled
                ? String(localized: "On · \(action) at ratio \(target)")
                : String(localized: "Off · Saved action: \(action) at ratio \(target)")
        }
        let supported = value(from: raw)
        if isSwitch {
            return supported.map { display($0, locale: locale) } ?? InspectorFormat.unavailable
        }
        if supported == .integer(-1) || supported == .integer(0) {
            return String(localized: "Unlimited")
        }
        let number: String
        if let supported {
            number = display(supported, locale: locale)
        } else if let reported = raw.inspectorNumber {
            let magnitude = abs(reported)
            number = (magnitude != 0 && magnitude < 0.000001) || magnitude >= 1e16
                ? reported.formatted(.number.locale(locale).notation(.scientific))
                : reported.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...12)))
        } else {
            return InspectorFormat.unavailable
        }
        return isSpeed ? String(localized: "\(number) KiB/s") : number
    }
}

struct TorrentOptionEditor: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var unlimited: Bool
    @State private var text: String
    let editor: TorrentOptionDraft.Editor
    let stage: (TorrentJSON) -> Void

    private var option: TorrentOption { editor.option }
    private var ratioRule: TorrentRatioRule? { TorrentRatioRule(value: editor.value) }
    private var compactTitle: String {
        switch option {
        case .downloadSpeed: String(localized: "Download limit")
        case .uploadSpeed: String(localized: "Upload limit")
        case .connections: String(localized: "Connections")
        case .uploadSlots: String(localized: "Upload slots")
        case .sequentialDownload, .prioritizeFirstLast, .autoManaged, .superSeeding: option.title
        case .ratioRule: String(localized: "Target ratio")
        }
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }
    private var parsed: TorrentJSON? {
        if let ratioRule {
            return TorrentRatioRule.parse(text, locale: locale).map {
                TorrentRatioRule(enabled: ratioRule.enabled, target: $0, remove: ratioRule.remove).value
            }
        }
        return unlimited ? .integer(editor.value == .integer(0) ? 0 : -1) : option.parse(text, locale: locale)
    }

    init(editor: TorrentOptionDraft.Editor, locale: Locale, stage: @escaping (TorrentJSON) -> Void) {
        self.editor = editor
        self.stage = stage
        let unlimited = editor.value == .integer(-1) || editor.value == .integer(0)
        _unlimited = State(initialValue: unlimited)
        let target = TorrentRatioRule(value: editor.value).map { TorrentRatioRule.display($0.target, locale: locale) }
        _text = State(initialValue: target ?? (unlimited ? "" : editor.option.display(editor.value, locale: locale)))
    }

    var body: some View {
        NavigationStack {
            Group {
                if typeSize.isAccessibilitySize {
                    Form {
                        Section {
                            if ratioRule == nil { modePicker.pickerStyle(.inline) }
                        } header: {
                            Text(ratioRule == nil ? option.title : compactTitle)
                                .font(.headline)
                                .textCase(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                        }
                        if !unlimited {
                            Section {
                                customInput
                            } footer: {
                                validation
                            }
                        }
                        stagingHelp
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if ratioRule == nil { modeButtons }
                            if !unlimited {
                                customInput
                                validation
                            }
                            stagingHelp
                        }
                        .padding(16)
                    }
                    .background(palette.background)
                }
            }
            .navigationTitle(typeSize.isAccessibilitySize ? "" : compactTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("inspector-option-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard let parsed else { return }
                        stage(parsed)
                        dismiss()
                    } label: {
                        Text("Done")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(parsed == nil)
                    .accessibilityIdentifier("inspector-option-done")
                }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private var modePicker: some View {
        Picker("Limit type", selection: $unlimited) {
            Text("Unlimited").tag(true)
            Text("Custom").tag(false)
        }
        .accessibilityIdentifier("inspector-option-mode")
    }

    private var modeButtons: some View {
        HStack(spacing: 2) {
            modeButton("Unlimited", selectsUnlimited: true)
            modeButton("Custom", selectsUnlimited: false)
        }
        .padding(4)
        .background(palette.selectedControl, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Limit type")
    }

    private func modeButton(_ title: LocalizedStringKey, selectsUnlimited: Bool) -> some View {
        let selected = unlimited == selectsUnlimited
        return Button {
            unlimited = selectsUnlimited
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(palette.primaryText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? palette.surface : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(selectsUnlimited ? "inspector-option-unlimited" : "inspector-option-custom")
    }

    @ViewBuilder
    private var customInput: some View {
        if option.isCount {
            countInput
        } else if typeSize.isAccessibilitySize {
            decimalInput
        } else {
            decimalInput
                .padding(.horizontal, 12)
                .background(palette.surface, in: .rect(cornerRadius: 12))
        }
    }

    private var countInput: some View {
        let field = TextField("Count", text: $text)
            .keyboardType(.numberPad)
            .font(.title3.weight(.semibold))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .foregroundStyle(palette.primaryText)
            .frame(minHeight: 44)
            .accessibilityIdentifier("inspector-option-input")

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    field
                    HStack {
                        countButton(increment: false)
                        Spacer()
                        countButton(increment: true)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    countButton(increment: false)
                    field
                    countButton(increment: true)
                }
            }
        }
        .padding(8)
        .background(palette.surface, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.border)
                .allowsHitTesting(false)
        }
    }

    private func countButton(increment: Bool) -> some View {
        let next = option.steppedCount(text, by: increment ? 1 : -1, locale: locale)
        return Button {
            if let next { text = next }
        } label: {
            Image(systemName: increment ? "plus" : "minus")
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(palette.accent)
                .background(palette.selectedControl, in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
                .opacity(next == nil ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(next == nil)
        .accessibilityLabel(increment ? Text("Increase count") : Text("Decrease count"))
        .accessibilityIdentifier(increment ? "inspector-option-increment" : "inspector-option-decrement")
    }

    private var decimalInput: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            TextField(option == .ratioRule ? "Target ratio" : "Speed in KiB/s", text: $text)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .frame(minHeight: 44)
                .accessibilityIdentifier("inspector-option-input")
            if option.isSpeed {
                Text("KiB/s")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
            }
        }
    }

    private var validation: some View {
        Text(option == .ratioRule ? String(localized: "Enter a ratio from 0 to 999999.") : option.rangeHint(locale: locale))
            .font(.footnote)
            .foregroundStyle(parsed == nil ? palette.destructive : palette.secondaryText)
            .accessibilityIdentifier("inspector-option-range")
    }

    private var stagingHelp: some View {
        Text("Done updates your draft. Save Changes applies it to this torrent.")
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
    }
}
