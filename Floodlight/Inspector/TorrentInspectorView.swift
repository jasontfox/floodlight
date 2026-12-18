import SwiftUI

struct TorrentInspectorView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .footnote) private var tabFontSize: CGFloat = 13
    @State private var model: TorrentInspectorModel
    @State private var presentation = InspectorPresentation()
    @State private var selectedCategory: Category = .overview
    @State private var expandedCategory: Category? = .overview
    @State private var showsOriginalName = false
    @State private var moveTarget: TorrentStorageControls.MoveTarget?
    @State private var removalConfirmation: TorrentRemovalControl.Confirmation?
    @State private var sectionPosition = ScrollPosition(idType: Category.self)

    let transfers: TorrentTransferActions
    let scope: TorrentTransferActions.Scope
    let initialTransferObservation: TorrentTransferActions.TransferObservation?
    let isVisible: Bool
    let didClose: () -> Void

    private enum Category: String, CaseIterable {
        case overview, files, trackers, peers, more

        var title: String {
            switch self {
            case .overview: String(localized: "Overview")
            case .files: String(localized: "Files")
            case .trackers: String(localized: "Trackers")
            case .peers: String(localized: "Peers")
            case .more: String(localized: "More")
            }
        }

        var section: InspectorSection? {
            switch self {
            case .overview: .overview
            case .files: .files
            case .trackers: .trackers
            case .peers: .peers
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
        isVisible: Bool,
        didClose: @escaping () -> Void
    ) {
        _model = State(initialValue: TorrentInspectorModel(
            row: torrent, endpoint: endpoint, store: connection, profileRevision: profileRevision
        ))
        self.transfers = transfers
        scope = TorrentTransferActions.Scope(endpoint: endpoint, profileRevision: profileRevision)
        self.initialTransferObservation = initialTransferObservation
        self.isVisible = isVisible
        self.didClose = didClose
    }

    private var palette: BrandPalette { BrandPalette(scheme: scheme) }
    private var active: Bool { isVisible && scenePhase == .active }
    private var readsActive: Bool {
        active && !transfers.isRunning && !transfers.requiresRemovalRefresh(for: model.hash)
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
        .sheet(isPresented: $showsOriginalName) {
            TorrentNameSheet(model: model, isPresented: $showsOriginalName, canEdit: readsActive)
        }
        .sheet(item: $moveTarget) { move in
            TorrentStorageControls.MoveSheet(torrent: move.name, location: move.location) { destination in
                guard !model.isRemoved, model.hash == move.id, transfers.matchesCurrentScope(move.scope),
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
                guard !model.isRemoved else { return }
                transfers.remove(.keepData, id: confirmation.id, expectedScope: confirmation.scope)
            }
            .accessibilityIdentifier("inspector-remove-keep-data")

            Button("Remove Torrent and Delete Data", role: .destructive) {
                guard !model.isRemoved else { return }
                transfers.remove(.deleteData, id: confirmation.id, expectedScope: confirmation.scope)
            }
            .accessibilityIdentifier("inspector-remove-delete-data")

            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("inspector-remove-cancel")
        } message: { _ in
            Text("Delete Data permanently deletes the torrent’s downloaded files on the Deluge server.")
        }
        .onChange(of: model.isRemoved) { _, isRemoved in
            if isRemoved {
                removalConfirmation = nil
                moveTarget = nil
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible { showsOriginalName = false }
        }
        .onChange(of: transfers.matchesCurrentScope(scope)) { _, matches in
            if !matches {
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
        .onChange(of: readsActive, initial: true) { _, isActive in
            if isActive {
                model.resume()
            } else {
                model.suspend()
            }
        }
        .onDisappear {
            removalConfirmation = nil
            moveTarget = nil
            model.suspend()
        }
    }

    private var navigationControls: some View {
        HStack {
            Button {
                showsOriginalName = false
                didClose()
            } label: {
                Label("Torrents", systemImage: "chevron.backward")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("inspector-back")

            Spacer()

            if !model.isRemoved {
                Button {
                    model.refresh(.overview)
                    if let section = selectedCategory.section, section != .overview {
                        model.refresh(section)
                    } else if selectedCategory == .more,
                              let section = presentation.moreSection,
                              section == .metadata || section == .pieces {
                        model.refresh(section)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!readsActive)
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
                            controls
                            removal
                        }
                    } else {
                        removal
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
                categoryContent(category)
            }
        }
    }

    private func show(_ category: Category) {
        selectedCategory = category
        expandedCategory = category
        if let section = category.section {
            model.refresh(section)
        } else if let section = presentation.moreSection, section == .metadata || section == .pieces {
            model.refresh(section)
        }
    }

    @ViewBuilder
    private func categoryContent(_ category: Category) -> some View {
        if let section = category.section {
            TorrentInspectorSectionView(
                model: model, presentation: presentation, section: section
            )
        } else {
            TorrentInspectorMoreView(
                model: model,
                presentation: presentation,
                storageControls: TorrentStorageControls(model: model, actions: transfers, scope: scope, palette: palette) {
                    moveTarget = $0
                },
                showOriginalName: { showsOriginalName = true }
            )
        }
    }
}

private struct InspectorActionPair: Layout {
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
