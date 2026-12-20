import SwiftUI
import UIKit

struct TorrentInspectorView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .footnote) private var tabFontSize: CGFloat = 13
    @State private var model: TorrentInspectorModel
    @State private var presentation = InspectorPresentation()
    @State private var selectedCategory: Category = .overview
    @State private var expandedCategory: Category? = .overview
    @State private var optionEditor: TorrentOptionDraft.Editor?
    @State private var showsRatioConfirmation = false
    @State private var showsOriginalName = false
    @State private var moveTarget: TorrentStorageControls.MoveTarget?
    @State private var removalConfirmation: TorrentRemovalControl.Confirmation?
    @State private var sectionPosition = ScrollPosition(idType: Category.self)

    let connection: ConnectionStore
    let draft: TorrentOptionDraft
    let transfers: TorrentTransferActions
    let scope: TorrentTransferActions.Scope
    let initialTransferObservation: TorrentTransferActions.TransferObservation?
    let isVisible: Bool
    let didClose: () -> Void

    private enum Category: String, CaseIterable {
        case overview, files, peers, options, more

        var title: String {
            switch self {
            case .overview: String(localized: "Overview")
            case .files: String(localized: "Files")
            case .peers: String(localized: "Peers")
            case .options: String(localized: "Options")
            case .more: String(localized: "More")
            }
        }

        var section: InspectorSection? {
            switch self {
            case .overview: .overview
            case .files: .files
            case .peers: .peers
            case .options: .options
            case .more: nil
            }
        }
    }

    init(
        connection: ConnectionStore,
        torrent: TorrentStatus,
        endpoint: URL,
        profileRevision: Int,
        transfers: TorrentTransferActions,
        initialTransferObservation: TorrentTransferActions.TransferObservation?,
        draft: TorrentOptionDraft,
        isVisible: Bool,
        didClose: @escaping () -> Void
    ) {
        _model = State(initialValue: TorrentInspectorModel(
            row: torrent, endpoint: endpoint, store: connection, profileRevision: profileRevision, optionDraft: draft
        ))
        self.connection = connection
        self.draft = draft
        self.transfers = transfers
        scope = TorrentTransferActions.Scope(endpoint: endpoint, profileRevision: profileRevision)
        self.initialTransferObservation = initialTransferObservation
        self.isVisible = isVisible
        self.didClose = didClose
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }
    private var active: Bool { isVisible && scenePhase == .active }
    private var lifecycleAllowsReads: Bool {
        active && !transfers.isRunning && !transfers.requiresRemovalRefresh(for: model.hash)
    }
    private var readsActive: Bool { lifecycleAllowsReads && !draft.isSaving }
    private var canSwipeBack: Bool {
        active && !draft.isSaving && optionEditor == nil && !showsOriginalName
            && moveTarget == nil && removalConfirmation == nil && !showsRatioConfirmation
    }

    private var selectedSectionToRefresh: InspectorSection? {
        switch selectedCategory {
        case .options: nil
        case .more: presentation.moreSection.flatMap { $0.refreshesWithMore ? $0 : nil }
        default: selectedCategory.section
        }
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(
            get: { removalConfirmation != nil },
            set: { if !$0 { removalConfirmation = nil } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            navigationControls
                .padding(.horizontal, 16)

            if model.isRemoved {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        heading

                        Text("Torrent no longer available")
                            .font(.headline)
                            .accessibilityIdentifier("inspector-removed")
                        optionFeedback
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            } else {
                GeometryReader { geometry in
                    let contentWidth = max(0, geometry.size.width - 32)
                    Group {
                        if tabsFit(width: contentWidth) {
                            ViewThatFits(in: .vertical) {
                                tabs
                                continuous
                            }
                        } else {
                            continuous
                        }
                    }
                }
            }
        }
        .foregroundStyle(palette.primaryText)
        .background(palette.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.isRemoved && (draft.hasEdits || draft.requiresRefresh) {
                optionActions
            }
        }
        .gesture(InspectorEdgePan(layoutDirection: layoutDirection, isEnabled: canSwipeBack) {
            if canSwipeBack { closeInspector() }
        })
        .sheet(item: $optionEditor, onDismiss: showPendingRatioConfirmation) { editor in
            TorrentOptionEditor(editor: editor, locale: locale) { desired in
                stageOption(desired, from: editor, showConfirmation: false)
            }
        }
        .sheet(isPresented: $showsOriginalName) {
            TorrentNameSheet(model: model, isPresented: $showsOriginalName, canEdit: readsActive)
        }
        .sheet(item: $moveTarget) { move in
            TorrentStorageControls.MoveSheet(torrent: move.name, location: move.location) { destination in
                guard !model.isRemoved, !draft.isSaving, model.hash == move.id, transfers.matchesCurrentScope(move.scope),
                      let current = model.downloadLocation,
                      TorrentStoragePath.matches(move.location, current),
                      TorrentStoragePath.canMove(from: current, to: destination) else { return }
                transfers.performStorage(.move(destination: destination), id: move.id, expectedScope: move.scope)
            }
        }
        .alert(
            "Remove \(removalConfirmation?.name ?? "")?",
            isPresented: isConfirmingRemoval,
            presenting: removalConfirmation
        ) { confirmation in
            Button("Remove Torrent, Keep Data", role: .destructive) {
                guard !model.isRemoved, !draft.hasEdits, !draft.isSaving, !draft.requiresRefresh else { return }
                transfers.remove(.keepData, id: confirmation.id, expectedScope: confirmation.scope)
            }
            .accessibilityIdentifier("inspector-remove-keep-data")

            Button("Remove Torrent and Delete Data", role: .destructive) {
                guard !model.isRemoved, !draft.hasEdits, !draft.isSaving, !draft.requiresRefresh else { return }
                transfers.remove(.deleteData, id: confirmation.id, expectedScope: confirmation.scope)
            }
            .accessibilityIdentifier("inspector-remove-delete-data")

            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("inspector-remove-cancel")
        } message: { _ in
            Text("Delete Data permanently deletes the torrent’s downloaded files on the Deluge server.")
        }
        .alert(
            "Remove \(model.name) at ratio?",
            isPresented: $showsRatioConfirmation,
            presenting: draft.ratioRemovalProposal
        ) { proposal in
            Button("Stage Removal Rule", role: .destructive) {
                guard canProposeRatioRemoval else {
                    draft.cancelRatioRemoval(proposal)
                    return
                }
                draft.confirmRatioRemoval(proposal, confirmed: model.confirmedValue(for: .ratioRule))
            }
            .accessibilityIdentifier("inspector-ratio-confirm-remove")
            Button("Cancel", role: .cancel) { draft.cancelRatioRemoval(proposal) }
                .accessibilityIdentifier("inspector-ratio-cancel-remove")
        } message: { proposal in
            let target = TorrentRatioRule.display(proposal.rule.target, locale: locale)
            Text("After Save Changes, Deluge may remove this torrent immediately if it already meets ratio \(target). Deluge keeps the downloaded files and may delete a copied .torrent file.")
        }
        .onChange(of: draft.ratioRemovalProposal?.id) { _, id in
            if id == nil { showsRatioConfirmation = false }
        }
        .onChange(of: canProposeRatioRemoval) { _, canPropose in
            if !canPropose { cancelPendingRatioConfirmation() }
        }
        .onChange(of: model.isRemoved) { _, isRemoved in
            if isRemoved {
                optionEditor = nil
                removalConfirmation = nil
                moveTarget = nil
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                optionEditor = nil
                showsOriginalName = false
            }
        }
        .onChange(of: transfers.matchesCurrentScope(scope)) { _, matches in
            if !matches {
                draft.invalidate()
                optionEditor = nil
                showsOriginalName = false
                removalConfirmation = nil
                moveTarget = nil
            }
        }
        .onChange(of: transfers.observation(for: model.hash), initial: true) { _, observation in
            guard let observation, observation != initialTransferObservation else { return }
            model.applyTransferObservation(observation.torrent)
        }
        .onChange(of: transfers.storageObservation(for: model.hash), initial: true) { _, observation in
            if let observation { model.applyStorageObservation(observation.status) }
        }
        .onChange(of: lifecycleAllowsReads, initial: true) { _, isActive in
            if isActive {
                model.resume()
            } else {
                model.suspend()
            }
        }
        .onDisappear {
            cancelPendingRatioConfirmation()
            removalConfirmation = nil
            moveTarget = nil
            model.suspend()
        }
    }

    private var canProposeRatioRemoval: Bool {
        readsActive && !draft.isInvalidated && !model.isRemoved && transfers.matchesCurrentScope(scope)
    }

    private func showPendingRatioConfirmation() {
        guard canProposeRatioRemoval else {
            cancelPendingRatioConfirmation()
            return
        }
        showsRatioConfirmation = draft.ratioRemovalProposal != nil
    }

    private func cancelPendingRatioConfirmation() {
        if let proposal = draft.ratioRemovalProposal { draft.cancelRatioRemoval(proposal) }
        showsRatioConfirmation = false
    }

    private func stageOption(
        _ desired: TorrentJSON, from editor: TorrentOptionDraft.Editor, showConfirmation: Bool = true
    ) {
        guard !model.isRemoved, transfers.matchesCurrentScope(scope), readsActive,
              model.optionDependencySatisfied(editor.option) else { return }
        if draft.stage(desired, from: editor, confirmed: model.confirmedValue(for: editor.option)) != nil,
           showConfirmation {
            showPendingRatioConfirmation()
        }
    }

    private func refreshOverview() {
        if draft.requiresRefresh {
            model.refreshOptions()
        } else {
            model.refresh(.overview)
        }
    }

    private func saveOptions() {
        guard readsActive, !model.isRemoved, transfers.matchesCurrentScope(scope),
              let edits = draft.startSaving() else { return }
        model.suspendForOptionSubmission()
        Task {
            let result = await submitOptionsWhenReady(edits)
            guard transfers.matchesCurrentScope(scope) else {
                draft.invalidate()
                return
            }
            model.applyOptionResult(result, requested: Set(edits.keys))
        }
    }

    private func submitOptionsWhenReady(_ edits: [TorrentOption: TorrentOptionEdit]) async -> TorrentOptionResult {
        let deadline = ContinuousClock().now + .seconds(13)
        while transfers.matchesCurrentScope(scope) {
            do {
                return try await connection.submitOptions(
                    edits, id: draft.hash, endpoint: draft.endpoint, profileRevision: draft.profileRevision
                )
            } catch ConnectionStore.StoreError.busy where ContinuousClock().now < deadline {
                // Only the command gate can throw busy, before any request is dispatched.
                do {
                    try await Task.sleep(for: .milliseconds(150))
                } catch {
                    return .unsent(ConnectionStore.message(for: error))
                }
            } catch {
                return .unsent(ConnectionStore.message(for: error))
            }
        }
        return .unsent(String(localized: "The connection changed before saving."))
    }

    @ViewBuilder
    private var optionFeedback: some View {
        if let feedback = draft.feedback {
            Text(feedback)
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .accessibilityIdentifier("inspector-options-feedback")
        }
    }

    private var optionActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            if draft.requiresRefresh {
                Text(draft.mayHaveApplied
                     ? "Deluge may already have applied changes. Refresh to check."
                     : "Refresh to check the unavailable options.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            }
            InspectorActionPair(stack: typeSize.isAccessibilitySize) {
                if draft.hasEdits {
                    Button {
                        draft.discard()
                    } label: {
                        Text("Discard")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent)
                    .disabled(draft.isSaving)
                    .accessibilityIdentifier("inspector-options-discard")
                }

                if draft.requiresRefresh {
                    Button {
                        refreshOverview()
                    } label: {
                        if draft.isRefreshing {
                            ProgressView("Refreshing…")
                                .frame(minHeight: 44)
                        } else {
                            Text("Refresh")
                                .frame(minHeight: 44)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!readsActive || draft.isRefreshing)
                    .accessibilityIdentifier("inspector-options-recovery-refresh")
                } else {
                    Button(action: saveOptions) {
                        if draft.isSaving {
                            ProgressView("Saving…")
                                .frame(minHeight: 44)
                        } else {
                            Text("Save Changes")
                                .frame(minHeight: 44)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(palette.action)
                    .foregroundStyle(palette.actionText)
                    .disabled(!readsActive || !draft.canSave)
                    .accessibilityIdentifier("inspector-options-save")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
    }

    private func closeInspector() {
        showsOriginalName = false
        didClose()
    }

    private var navigationControls: some View {
        HStack {
            Button(action: closeInspector) {
                Label("Torrents", systemImage: "chevron.backward")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .disabled(draft.isSaving)
            .accessibilityIdentifier("inspector-back")

            Spacer()

            if !model.isRemoved {
                Button {
                    refreshOverview()
                    if let section = selectedSectionToRefresh, section != .overview {
                        model.refresh(section)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!readsActive || draft.isRefreshing)
                .accessibilityLabel("Refresh torrent")
                .accessibilityIdentifier("inspector-refresh")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accent)
    }

    private var heading: some View {
        let title = model.friendlyTitle ?? model.name

        return HStack(alignment: .top, spacing: 8) {
            Text(verbatim: title)
                .font(.title.bold())
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inspector-title")

            Button {
                showsOriginalName = true
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 30, height: 30)
                    .background(palette.selectedControl, in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Full Name")
            .disabled(draft.isSaving || model.isRemoved)
            .accessibilityIdentifier("inspector-full-name")
        }
    }

    private var header: some View {
        let controls = TorrentTransferControls(
            actions: transfers, id: model.hash, name: model.name, state: model.state,
            scope: scope, palette: palette, isQueue: false
        )

        let removal = TorrentRemovalControl(
            actions: transfers, id: model.hash, name: model.name, scope: scope, palette: palette,
            confirm: { removalConfirmation = $0 }
        )

        return VStack(alignment: .leading, spacing: 12) {
            heading
            TorrentInspectorSummary(model: model, palette: palette) {
                VStack(spacing: 8) {
                    Divider().overlay(palette.summaryLabel.opacity(0.26))

                    if controls.isPresented {
                        InspectorActionPair(stack: typeSize.isAccessibilitySize) {
                            controls.disabled(draft.isSaving || draft.isRefreshing)
                            removal.disabled(draft.hasEdits || draft.isSaving || draft.requiresRefresh)
                        }
                    } else {
                        removal.disabled(draft.hasEdits || draft.isSaving || draft.requiresRefresh)
                    }
                }
            }
            controls.feedback
            removal.feedback
            if case .failed = model.loadState(.overview) {
                Text(model.hasLoaded(.overview) ? "Transfer summary is out of date" : "Could not load transfer summary")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityIdentifier("inspector-summary-error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tabsFit(width: CGFloat) -> Bool {
        guard !typeSize.isAccessibilitySize else { return false }
        let labelsWidth = Category.allCases.reduce(CGFloat.zero) { width, category in
            width + tabMinimumWidth(category)
        }
        return labelsWidth + 16 <= width
    }

    private func tabMinimumWidth(_ category: Category) -> CGFloat {
        let font = UIFont.systemFont(ofSize: tabFontSize, weight: .semibold)
        let titleWidth = (category.title as NSString).size(withAttributes: [.font: font]).width
        return max(44, ceil(titleWidth) + 16)
    }

    private var tabs: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            HStack(spacing: 2) {
                ForEach(Category.allCases, id: \.self, content: tabButton)
            }
            .padding(4)
            .background(palette.selectedControl, in: .rect(cornerRadius: 12))

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selectedCategory.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    optionFeedback
                    categoryContent(selectedCategory)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 16)
            }
            .frame(minHeight: 88, idealHeight: 88, maxHeight: .infinity)
            .id(selectedCategory)
        }
        .padding(.horizontal, 16)
    }

    private func tabButton(_ category: Category) -> some View {
        let selected = category == selectedCategory
        return Button {
            if !selected {
                show(category)
            }
        } label: {
            Text(category.title)
                .font(.system(size: tabFontSize, weight: .semibold))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minWidth: tabMinimumWidth(category), maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? palette.primaryText : palette.secondaryText)
                .background(selected ? palette.surface : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("inspector-tab-\(category.rawValue)")
    }

    private var continuous: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                header
                if expandedCategory == nil { optionFeedback }
                ForEach(Category.allCases, id: \.self) { category in
                    continuousSection(category)
                        .id(category)
                }
            }
            .scrollTargetLayout()
            .padding(.bottom, 16)
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollPosition($sectionPosition)
        .onAppear {
            if selectedCategory == .overview {
                sectionPosition.scrollTo(edge: .top)
            } else {
                sectionPosition.scrollTo(id: selectedCategory, anchor: .top)
            }
        }
    }

    private func continuousSection(_ category: Category) -> some View {
        let expanded = expandedCategory == category
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if expanded {
                    expandedCategory = nil
                } else {
                    show(category)
                    sectionPosition.scrollTo(id: category, anchor: .top)
                }
            } label: {
                HStack {
                    Text(category.title)
                        .font(.headline)
                    Spacer(minLength: 12)
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.subheadline.weight(.semibold))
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
            .accessibilityIdentifier("inspector-section-\(category.rawValue)")

            if expanded {
                optionFeedback
                categoryContent(category)
            }
        }
    }

    private func show(_ category: Category) {
        selectedCategory = category
        expandedCategory = category
        if let section = selectedSectionToRefresh {
            model.refresh(section)
        }
    }

    @ViewBuilder
    private func categoryContent(_ category: Category) -> some View {
        if let section = category.section {
            TorrentInspectorSectionView(
                model: model, presentation: presentation, section: section,
                draft: draft, canEditOptions: readsActive && !draft.isRefreshing,
                editOption: { optionEditor = $0 },
                stageOption: { stageOption($0, from: $1) },
                keepOption: { if draft.keepEdit($0) != nil { showPendingRatioConfirmation() } }
            )
            .disabled(draft.isSaving)
        } else {
            TorrentInspectorMoreView(
                model: model,
                presentation: presentation,
                storageControls: TorrentStorageControls(model: model, actions: transfers, scope: scope, palette: palette) {
                    moveTarget = $0
                },
                commandInProgress: draft.isSaving || draft.isRefreshing,
                showOriginalName: { if !draft.isSaving { showsOriginalName = true } }
            )
        }
    }
}

enum TorrentInspectorBackSwipe {
    static func shouldClose(translation: CGSize, layoutDirection: LayoutDirection) -> Bool {
        let inward = layoutDirection == .rightToLeft ? -translation.width : translation.width
        return inward >= 64 && inward > abs(translation.height)
    }
}

private struct InspectorEdgePan: UIGestureRecognizerRepresentable {
    let layoutDirection: LayoutDirection
    let isEnabled: Bool
    let onClose: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = false
        updateUIGestureRecognizer(recognizer, context: context)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        let edge: UIRectEdge = layoutDirection == .rightToLeft ? .right : .left
        if recognizer.edges != edge { recognizer.edges = edge }
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: recognizer.view)
        if TorrentInspectorBackSwipe.shouldClose(
            translation: CGSize(width: translation.x, height: translation.y),
            layoutDirection: layoutDirection
        ) {
            onClose()
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let scrollView = otherGestureRecognizer.view as? UIScrollView else { return false }
            return otherGestureRecognizer === scrollView.panGestureRecognizer
        }
    }
}

struct InspectorActionPair: Layout {
    let stack: Bool
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = arrangement(for: proposal.width, subviews: subviews)
        return CGSize(
            width: layout.width,
            height: height(of: subviews, width: layout.itemWidth, stacked: layout.stacked)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(for: bounds.width, subviews: subviews)
        let itemProposal = ProposedViewSize(width: layout.itemWidth, height: nil)
        var point = bounds.origin

        for subview in subviews {
            subview.place(at: point, anchor: .topLeading, proposal: itemProposal)
            if layout.stacked {
                point.y += subview.sizeThatFits(itemProposal).height + spacing
            } else {
                point.x += layout.itemWidth + spacing
            }
        }
    }

    private func arrangement(for width: CGFloat?, subviews: Subviews)
        -> (width: CGFloat, itemWidth: CGFloat, stacked: Bool) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let rowWidth = ideal * 2 + spacing
        let availableWidth = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? (stack ? ideal : rowWidth)
        let stacked = stack || availableWidth < rowWidth
        return (availableWidth, stacked ? availableWidth : (availableWidth - spacing) / 2, stacked)
    }

    private func height(of subviews: Subviews, width: CGFloat, stacked: Bool) -> CGFloat {
        let proposal = ProposedViewSize(width: width, height: nil)
        let heights = subviews.map { $0.sizeThatFits(proposal).height }
        if stacked {
            return heights.reduce(0, +) + spacing
        }
        return heights.max() ?? 0
    }
}
