import SwiftUI
import UIKit

struct TorrentNameSheet: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var preview: String?
    @State private var feedback: String?

    let model: TorrentInspectorModel
    @Binding var isPresented: Bool
    let canEdit: Bool

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }

    var body: some View {
        let name = model.originalName
        let savedTitle = model.friendlyTitle

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let savedTitle, let scope = model.titleScope {
                        savedNameCard(savedTitle, original: name, scope: scope)
                    } else {
                        originalName(name)
                        if let scope = model.titleScope {
                            titleControls(for: scope, original: name)
                        }
                    }

                    if let feedback {
                        Text(feedback)
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityIdentifier("torrent-name-sheet-feedback")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .foregroundStyle(palette.primaryText)
            .background(palette.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if savedTitle == nil {
                    copyButton(fullWidth: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(palette.surface)
                }
            }
            .navigationTitle("Full Name")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        invalidate()
                        dismiss()
                    }
                    .accessibilityIdentifier("torrent-name-sheet-done")
                }
            }
        }
        .tint(palette.accent)
        .onChange(of: model.titleScope) { _, _ in invalidate() }
        .onChange(of: savedTitle) { _, title in
            if title != nil { invalidate() }
        }
        .onChange(of: canEdit) { _, enabled in
            if !enabled { invalidate() }
        }
        .onChange(of: isPresented) { _, presented in
            if !presented { invalidate() }
        }
        .onDisappear { invalidate() }
    }

    @ViewBuilder
    private func titleControls(for scope: TorrentInspectorModel.TitleScope, original: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            titleButton("Suggest title", id: "torrent-name-sheet-suggest") {
                preview = nil
                run {
                    let title = try await TorrentTitleSuggestion.suggest(for: original)
                    try Task.checkCancellation()
                    guard isPresented, model.titleScope == scope else { return }
                    preview = title
                    if title == nil { feedback = String(localized: "No title suggestion found.") }
                }
            }
            .buttonStyle(.bordered)

            if let preview {
                titleValue("Suggested title", preview, id: "torrent-name-sheet-preview")
                approveButton(preview, for: scope)
            }

            if task != nil {
                ProgressView(preview == nil ? "Suggesting title…" : "Checking torrent name…")
                    .accessibilityIdentifier("torrent-name-sheet-progress")
            }
        }
        .disabled(!canEdit || task != nil)
    }

    private func savedNameCard(
        _ title: String,
        original: String,
        scope: TorrentInspectorModel.TitleScope
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                nameLabel("Saved title")
                Text(verbatim: title)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("torrent-name-sheet-saved-title")
            }

            Divider().overlay(palette.border)

            VStack(alignment: .leading, spacing: 4) {
                nameLabel("Original name")
                originalName(original)
            }

            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 8) {
                        savedNameActions(for: scope)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    savedNameActions(for: scope)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(palette.surface, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(palette.border)
        }
    }

    private func nameLabel(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func originalName(_ name: String) -> some View {
        Text(verbatim: name)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("torrent-name-sheet-name")
    }

    @ViewBuilder
    private func savedNameActions(for scope: TorrentInspectorModel.TitleScope) -> some View {
        copyButton()

        titleButton("Use original name", id: "torrent-name-sheet-use-original") {
            feedback = nil
            do {
                try model.clearTitle(for: scope)
                preview = nil
            } catch is CancellationError {
                invalidate()
            } catch {
                feedback = String(localized: "Could not clear the saved title.")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .disabled(!canEdit || task != nil)
    }

    private func copyButton(fullWidth: Bool = false) -> some View {
        titleButton("Copy name", id: "torrent-name-sheet-copy", fullWidth: fullWidth) {
            UIPasteboard.general.string = model.originalName
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private func approveButton(_ preview: String, for scope: TorrentInspectorModel.TitleScope) -> some View {
        titleButton("Use title", id: "torrent-name-sheet-use-title") {
            run {
                let didSave = try await model.approveTitle(preview, for: scope, isPresented: { isPresented })
                try Task.checkCancellation()
                self.preview = nil
                if !didSave {
                    feedback = String(localized: "The torrent changed.")
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.action)
        .foregroundStyle(palette.actionText)
    }

    private func titleValue(_ label: LocalizedStringKey, _ title: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
        }
    }

    private func titleButton(
        _ title: LocalizedStringKey,
        id: String,
        fullWidth: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        guard task == nil, isPresented else { return }
        feedback = nil
        task = Task {
            defer {
                if !Task.isCancelled { task = nil }
            }
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch TorrentInspectorModel.TitleSaveError.storage {
                guard !Task.isCancelled else { return }
                feedback = String(localized: "Could not save the title.")
            } catch {
                guard !Task.isCancelled else { return }
                feedback = ConnectionStore.message(for: error)
            }
        }
    }

    private func invalidate() {
        task?.cancel()
        task = nil
        preview = nil
        feedback = nil
    }
}
