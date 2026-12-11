// The browse area of Import Apps. It shows Steam's Trending lists (Top Sellers, Most
// Played, New Releases, Specials) or the results of a search as a grid of capsule-art
// cards; a click opens the game in place (store preview and "Get This Game") and Back
// returns to the grid where it was. It has no scroll view of its own: the Import page
// scrolls as a whole, and `pageScroll` points at that scroll view.
import AppKit

// One game in a grid: the shared capsule card, plus the app ID it opens.
@MainActor
private final class GameCardView: CapsuleCardView {
    let appID: Int
    /// What LuaTools and the preview are told: the store name, or the digits the user
    /// typed for an app-ID search until the store has named the game.
    private(set) var gameName: String
    /// The card has the keyboard (so Return presses it, not the Import button).
    var onFocusChange: ((Bool) -> Void)?

    init(appID: Int, gameName: String, displayName: String, detail: String) {
        self.appID = appID
        self.gameName = gameName
        super.init(name: displayName, detail: detail)
        setAccessibilityHelp("Shows the store preview")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// An app-ID search card gets the store's name once it is known.
    func resolve(name: String) {
        gameName = name
        setTexts(name: name, detail: "App \(appID)")
    }

    /// Shows "In Review" or "In Library" over the art (review wins: it is the pending step).
    func apply(_ status: LibraryStatus) {
        if status.inReview {
            setBadge("In Review", symbol: "clock")
        } else if status.inLibrary {
            setBadge("In Library", symbol: "checkmark")
        } else {
            setBadge(nil)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }
}

final class GameBrowserViewController: NSViewController {
    /// A fetched ZIP, ready for the Import review. The receiver owns the file.
    var onDownload: ((URL) -> Void)?
    /// True from the start of a download until it finishes, fails or is cancelled.
    var onFetchingChanged: ((Bool) -> Void)?
    /// A card or the /login code field has the keyboard, so Return must not reach Import.
    var onReturnClaimChanged: ((Bool) -> Void)?
    /// The browser left the search results by itself (the × button, or a search cut short),
    /// so the page should empty its search field.
    var onSearchEnded: (() -> Void)?
    /// Whether a game is in the library or the review list. Asked fresh each time.
    var libraryStatusProvider: ((Int) -> LibraryStatus)?
    /// "Show in Apps" in the game detail.
    var onShowInApps: (() -> Void)?
    /// The Import page's scroll view: it keeps the grid position across detail and Back.
    weak var pageScroll: NSScrollView?

    // Trending header: caption, "Updated …" and refresh, with the list switcher below.
    private let sectionPicker = NSSegmentedControl()
    private let updatedLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var refreshButton: NSButton!
    private var trendingHeader: NSStackView!

    // Search header: "Results for “…”" with a clear button.
    private let resultsCaption = NSTextField(labelWithString: "")
    private var clearButton: NSButton!
    private var resultsHeader: NSStackView!

    private let stateGlyph = NSImageView()
    private let stateTitle = NSTextField(labelWithString: "")
    private let stateDetail = NSTextField(wrappingLabelWithString: "")
    private var retryButton: NSButton!
    private var stateView: NSStackView!

    // The two grids (Trending keeps its cards while a search is shown) and Load More.
    private let trendingGrid = AdaptiveGridView()
    private let resultsGrid = AdaptiveGridView()
    private var loadMoreButton: NSButton!
    private let loadMoreSpinner = NSProgressIndicator()
    private var loadMoreRow: NSStackView!

    // The detail that replaces the grid: Back, the preview and "Get This Game".
    private var detailSection: NSStackView!
    private var backButton: NSButton!
    private let preview = GamePreviewView()
    private let fetchControls = LuaToolsFetchView()
    private var libraryIcon: NSImageView!
    private var libraryLabel: NSTextField!
    private var showInAppsButton: NSButton!
    private var libraryRow: NSStackView!
    private var drmIcon: NSImageView!
    private var drmLabel: NSTextField!
    private var drmRow: NSStackView!

    private enum Mode { case trending, results }
    private enum ListState: Equatable { case loading, empty, failed(String), loaded }

    private var mode = Mode.trending
    private var inDetail = false
    private var trendingState = ListState.loading
    private var resultsState = ListState.loading
    private var lastTerm = ""
    // Where the page was scrolled when a game was opened.
    private var savedScrollY: CGFloat = 0
    private var cardHasFocus = false
    private var codeFieldFocused = false
    private var claimsReturn = false

    private var sections: [TrendingSection] = []
    private var selectedList: TrendingList = .topSellers
    private var loadedAt: Date?
    private var art: [Int: NSImage] = [:]

    // Each running load is kept so a newer one, a list change, Back or leaving the page
    // can cancel it; every task checks Task.isCancelled before touching the UI.
    private var loadTask: Task<Void, Never>?
    private var moreTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var trendingArtTasks: [Task<Void, Never>] = []
    private var resultsArtTasks: [Task<Void, Never>] = []

    private static let staleAfter: TimeInterval = 5 * 60

    var isFetching: Bool { fetchControls.isFetching }
    var isShowingResults: Bool { mode == .results }
    var isShowingDetail: Bool { inDetail }

    // MARK: - View

    override func loadView() {
        sectionPicker.segmentStyle = .automatic
        sectionPicker.trackingMode = .selectOne
        sectionPicker.target = self
        sectionPicker.action = #selector(sectionChanged)
        sectionPicker.translatesAutoresizingMaskIntoConstraints = false
        sectionPicker.setAccessibilityLabel("Trending list")

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Loading")

        updatedLabel.font = Typography.caption
        updatedLabel.textColor = Colors.secondaryText
        updatedLabel.lineBreakMode = .byTruncatingTail
        updatedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        refreshButton = makeButton(title: "", target: self, action: #selector(refreshAction))
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
        refreshButton.imagePosition = .imageOnly
        refreshButton.toolTip = "Refresh"
        refreshButton.setAccessibilityLabel("Refresh trending games")

        let caption = settingsGroupLabel("Trending")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let titleRow = NSStackView(views: [caption, spacer, spinner, updatedLabel, refreshButton])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8
        trendingHeader = NSStackView(views: [titleRow, sectionPicker])
        trendingHeader.orientation = .vertical
        trendingHeader.alignment = .leading
        trendingHeader.spacing = 10
        titleRow.widthAnchor.constraint(equalTo: trendingHeader.widthAnchor).isActive = true

        buildResultsHeader()
        buildStateView()
        buildGrids()
        buildDetail()

        let stack = NSStackView(views: [trendingHeader, resultsHeader, stateView,
                                        trendingGrid, resultsGrid, loadMoreRow, detailSection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            trendingHeader.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultsHeader.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stateView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            trendingGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultsGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            loadMoreRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = root
        refreshLayoutState()
    }

    private func buildResultsHeader() {
        resultsCaption.font = Typography.sectionHeader
        resultsCaption.textColor = Colors.secondaryText
        resultsCaption.lineBreakMode = .byTruncatingTail
        resultsCaption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        clearButton = NSButton(title: "", target: self, action: #selector(clearSearchAction))
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isBordered = false
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                    accessibilityDescription: "Clear search")
        clearButton.contentTintColor = Colors.secondaryText
        clearButton.imagePosition = .imageOnly
        clearButton.toolTip = "Clear search"
        clearButton.setAccessibilityLabel("Clear search and show trending games")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        resultsHeader = NSStackView(views: [resultsCaption, clearButton, spacer])
        resultsHeader.orientation = .horizontal
        resultsHeader.alignment = .centerY
        resultsHeader.spacing = 6
    }

    private func buildStateView() {
        stateGlyph.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        stateGlyph.contentTintColor = Colors.quiet
        stateGlyph.setAccessibilityElement(false)

        stateTitle.font = Typography.body
        stateTitle.textColor = Colors.secondaryText
        stateTitle.alignment = .center

        stateDetail.font = Typography.caption
        stateDetail.textColor = Colors.quiet
        stateDetail.alignment = .center
        stateDetail.maximumNumberOfLines = 3
        stateDetail.isSelectable = false

        retryButton = makeButton(title: "Try Again", target: self, action: #selector(retryAction))

        stateView = NSStackView(views: [stateGlyph, stateTitle, stateDetail, retryButton])
        stateView.orientation = .vertical
        stateView.alignment = .centerX
        stateView.spacing = 4
        stateView.setCustomSpacing(8, after: stateGlyph)
        stateView.setCustomSpacing(12, after: stateDetail)
        stateView.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 32, right: 0)
        stateDetail.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
    }

    private func buildGrids() {
        for (grid, label) in [(trendingGrid, "Trending games"), (resultsGrid, "Search results")] {
            grid.minItemWidth = CapsuleCardView.minWidth
            grid.spacing = 14
            grid.itemHeight = CapsuleCardView.height(forWidth:)
            grid.setAccessibilityElement(true)
            grid.setAccessibilityRole(.group)
            grid.setAccessibilityLabel(label)
        }

        loadMoreButton = makeButton(title: "Load More", target: self, action: #selector(loadMoreAction))
        loadMoreButton.setAccessibilityLabel("Load more games")
        loadMoreSpinner.style = .spinning
        loadMoreSpinner.controlSize = .small
        loadMoreSpinner.isDisplayedWhenStopped = false
        loadMoreSpinner.setAccessibilityLabel("Loading more games")
        let left = NSView(), right = NSView()
        loadMoreRow = NSStackView(views: [left, loadMoreButton, loadMoreSpinner, right])
        loadMoreRow.orientation = .horizontal
        loadMoreRow.alignment = .centerY
        loadMoreRow.spacing = 8
        loadMoreRow.distribution = .fill
        left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
    }

    private func buildDetail() {
        backButton = makeButton(title: "Back to Trending", target: self, action: #selector(backAction))
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        backButton.imagePosition = .imageLeading
        let backRow = NSStackView(views: [backButton])
        backRow.orientation = .horizontal

        fetchControls.onDownload = { [weak self] file in
            guard let self, let onDownload = self.onDownload else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            // The page shows the ZIP in its review list; the browser goes back to its
            // list so the next game is one click away.
            self.closeDetail(restoreScroll: false)
            onDownload(file)
        }
        // Back stays off while a fetch runs; its game keeps the page until it ends.
        fetchControls.onFetchingChanged = { [weak self] fetching in
            guard let self else { return }
            self.backButton.isEnabled = !fetching
            self.clearButton.isEnabled = !fetching
            self.onFetchingChanged?(fetching)
        }
        fetchControls.onEditingChanged = { [weak self] focused in
            self?.codeFieldFocused = focused
            self?.reevaluateReturnClaim()
        }

        // Where the game stands (in the library, in review), above the fetch controls.
        libraryIcon = NSImageView()
        libraryIcon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        libraryIcon.translatesAutoresizingMaskIntoConstraints = false
        libraryIcon.setAccessibilityElement(false)
        libraryLabel = NSTextField(labelWithString: "")
        libraryLabel.font = Typography.caption
        libraryLabel.textColor = Colors.secondaryText
        libraryLabel.lineBreakMode = .byTruncatingTail
        libraryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showInAppsButton = makeButton(title: "Show in Apps", target: self, action: #selector(showInAppsAction))
        showInAppsButton.controlSize = .small
        showInAppsButton.setAccessibilityLabel("Show this game in Apps")
        libraryRow = NSStackView(views: [libraryIcon, libraryLabel, showInAppsButton])
        libraryRow.orientation = .horizontal
        libraryRow.alignment = .centerY
        libraryRow.spacing = 8
        libraryRow.isHidden = true
        // Third-party DRM, from the store page. Informs only; Fetch stays available.
        drmIcon = NSImageView()
        drmIcon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        drmIcon.translatesAutoresizingMaskIntoConstraints = false
        drmIcon.setContentHuggingPriority(.required, for: .horizontal)
        drmIcon.setAccessibilityElement(false)
        drmLabel = NSTextField(wrappingLabelWithString: "")
        drmLabel.font = Typography.caption
        drmLabel.textColor = Colors.secondaryText
        drmLabel.isSelectable = false
        drmLabel.lineBreakMode = .byWordWrapping
        drmLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        drmLabel.setAccessibilityElement(false)
        drmRow = NSStackView(views: [drmIcon, drmLabel])
        drmRow.orientation = .horizontal
        drmRow.alignment = .top
        drmRow.spacing = 8
        drmRow.isHidden = true
        preview.onDetailsLoaded = { [weak self] details in self?.applyDetailDRM(details.drm) }
        let getContent = NSStackView(views: [libraryRow, drmRow, fetchControls])
        getContent.orientation = .vertical
        getContent.alignment = .leading
        getContent.spacing = 10
        libraryRow.widthAnchor.constraint(lessThanOrEqualTo: getContent.widthAnchor).isActive = true
        drmRow.widthAnchor.constraint(equalTo: getContent.widthAnchor).isActive = true
        fetchControls.widthAnchor.constraint(equalTo: getContent.widthAnchor).isActive = true
        let getSection = makeGetThisGameSection(getContent)

        detailSection = NSStackView(views: [backRow, preview, getSection])
        detailSection.orientation = .vertical
        detailSection.alignment = .leading
        detailSection.spacing = 14
        detailSection.setCustomSpacing(20, after: preview)
        preview.widthAnchor.constraint(equalTo: detailSection.widthAnchor).isActive = true
        getSection.widthAnchor.constraint(equalTo: detailSection.widthAnchor).isActive = true
    }

    // MARK: - Library indicators

    /// Re-reads which games are in the library or the review list and updates every
    /// card and the open detail. Cheap: one pass over the cards on screen.
    func refreshLibraryIndicators() {
        guard let provider = libraryStatusProvider else { return }
        for grid in [trendingGrid, resultsGrid] {
            for case let card as GameCardView in grid.items { card.apply(provider(card.appID)) }
        }
        if inDetail, let game = fetchControls.game { applyDetailStatus(provider(game.id)) }
    }

    private func applyDetailStatus(_ status: LibraryStatus) {
        fetchControls.isAlreadyInLibrary = status.inLibrary
        libraryRow.isHidden = status.isNone
        showInAppsButton.isHidden = !status.inLibrary
        let text: String
        if status.inReview {
            text = status.inLibrary
                ? "In Review · Also in your library. It is already waiting in the review list."
                : "In Review · Already waiting in the review list. Fetching it again won’t add a second copy."
        } else {
            text = "In your library · Fetching again updates its keys"
        }
        libraryLabel.stringValue = text
        libraryLabel.toolTip = text
        libraryIcon.image = NSImage(systemSymbolName: status.inReview ? "clock" : "checkmark.circle.fill",
                                    accessibilityDescription: nil)
        libraryIcon.contentTintColor = status.inReview ? Colors.secondaryText : .systemGreen
        libraryRow.setAccessibilityElement(true)
        libraryRow.setAccessibilityRole(.group)
        libraryRow.setAccessibilityLabel(text)
    }

    /// Shows a warning above Fetch for Denuvo or other third-party DRM. An account-only
    /// notice or none hides it. Never disables Fetch.
    func applyDetailDRM(_ drm: ExternalDRM?) {
        guard let drm, drm.isOutsideDRM else {
            drmRow.isHidden = true
            drmLabel.stringValue = ""
            drmLabel.toolTip = nil
            drmRow.toolTip = nil
            drmRow.setAccessibilityElement(false)
            return
        }
        let critical = drm.severity == .critical
        drmIcon.image = NSImage(systemSymbolName: critical ? "exclamationmark.shield.fill" : "lock.shield.fill",
                                accessibilityDescription: nil)
        drmIcon.contentTintColor = critical ? .systemRed : .systemOrange
        drmLabel.textColor = critical ? .labelColor : Colors.secondaryText
        drmLabel.stringValue = drm.summaryText
        let tip = drm.detailText ?? drm.summaryText
        drmLabel.toolTip = tip
        drmRow.toolTip = tip
        drmRow.isHidden = false
        drmRow.setAccessibilityElement(true)
        drmRow.setAccessibilityRole(.group)
        drmRow.setAccessibilityLabel(drm.accessibilitySummary)
    }

    @objc private func showInAppsAction() { onShowInApps?() }

    // MARK: - Page hooks

    /// The importer is reading or applying files, so fetches wait.
    func setImporterBusy(_ busy: Bool) {
        LuaToolsSession.shared.importerBusy = busy
    }

    func pageShown() {
        // The Apps page may have removed games while this page was away.
        refreshLibraryIndicators()
        let stale = loadedAt.map { Date().timeIntervalSince($0) > Self.staleAfter } ?? true
        if loadTask == nil, mode == .trending, sections.isEmpty || (stale && !inDetail) {
            load(refresh: false)
        }
        refreshUpdatedLabel()
    }

    // Leaving the page stops the list load, Load More, the search, the art loads, the
    // preview and any source check or fetch. A fetch that still completes deletes its
    // own file.
    func pageLeft() {
        loadTask?.cancel()
        loadTask = nil
        cancelLoadMore()
        cancelTrendingArt()
        cancelResultsArt()
        spinner.stopAnimation(nil)
        refreshButton.isEnabled = true

        // A search cut short leaves no half-made results.
        if searchTask != nil { endSearch() }

        let cutShort = fetchControls.isChecking || preview.isLoading
        preview.cancel()
        if fetchControls.isFetching {
            fetchControls.cancelInFlight()
        } else if cutShort {
            closeDetail(restoreScroll: false)
        }
    }

    /// Escape: cancel a running fetch, else close an open game. False when neither applies.
    func handleEscape() -> Bool {
        if fetchControls.isFetching {
            fetchControls.cancelInFlight()
            return true
        }
        if inDetail {
            closeDetail()
            return true
        }
        return false
    }

    // MARK: - Layout state

    private func refreshLayoutState() {
        let browsing = !inDetail
        let trending = mode == .trending
        let state = trending ? trendingState : resultsState
        let loaded = state == .loaded
        trendingHeader.isHidden = !(browsing && trending)
        sectionPicker.isHidden = !(trendingState == .loaded)
        resultsHeader.isHidden = !(browsing && !trending)
        stateView.isHidden = !(browsing && !loaded)
        trendingGrid.isHidden = !(browsing && trending && loaded)
        resultsGrid.isHidden = !(browsing && !trending && loaded)
        loadMoreRow.isHidden = !(browsing && trending && loaded && hasMore)
        detailSection.isHidden = !inDetail
        updateStateContent()
        reevaluateReturnClaimSoon()
    }

    private var hasMore: Bool { selectedIndex.map { sections[$0].hasMore } ?? false }

    private func updateStateContent() {
        switch (mode, mode == .trending ? trendingState : resultsState) {
        case (_, .loaded):
            break
        case (.trending, .loading):
            setState(symbol: "chart.line.uptrend.xyaxis", "Loading trending games…", "", retry: false)
        case (.trending, .empty):
            setState(symbol: "tray", "Nothing is trending right now.", "Try again in a few minutes.", retry: true)
        case (.trending, .failed(let message)):
            setState(symbol: "wifi.exclamationmark", "Couldn’t load trending games.", message, retry: true)
        case (.results, .loading):
            setState(symbol: "magnifyingglass", "Searching…", "", retry: false)
        case (.results, .empty):
            setState(symbol: "questionmark.circle", "No games found.",
                     "Try another name, or a Steam app ID.", retry: false)
        case (.results, .failed(let message)):
            setState(symbol: "wifi.exclamationmark", "Couldn’t search.", message, retry: true)
        }
    }

    private func setState(symbol: String, _ title: String, _ detail: String, retry: Bool) {
        stateGlyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        stateTitle.stringValue = title
        stateDetail.stringValue = detail
        stateDetail.isHidden = detail.isEmpty
        retryButton.isHidden = !retry
    }

    // MARK: - Return key

    private func reevaluateReturnClaimSoon() {
        DispatchQueue.main.async { [weak self] in self?.reevaluateReturnClaim() }
    }

    private func reevaluateReturnClaim() {
        let responder = view.window?.firstResponder
        cardHasFocus = (responder as? GameCardView).map { $0.isDescendant(of: view) } ?? false
        let claim = cardHasFocus || codeFieldFocused
        guard claim != claimsReturn else { return }
        claimsReturn = claim
        onReturnClaimChanged?(claim)
    }

    private func cardFocusChanged(_ focused: Bool) {
        cardHasFocus = focused
        let claim = focused || codeFieldFocused
        guard claim != claimsReturn else { return }
        claimsReturn = claim
        onReturnClaimChanged?(claim)
    }

    // MARK: - Page scrolling

    private var pageY: CGFloat { pageScroll?.contentView.bounds.origin.y ?? 0 }

    private func scrollPage(to y: CGFloat) {
        guard let scroll = pageScroll else { return }
        scroll.documentView?.layoutSubtreeIfNeeded()
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The top of this area in the page's coordinates.
    private var browseTop: CGFloat {
        guard let doc = pageScroll?.documentView else { return 0 }
        doc.layoutSubtreeIfNeeded()
        return doc.convert(view.bounds, from: view).minY
    }

    // If the page is scrolled past the top of this area (or it is far below the fold),
    // bring the top of the area back into view.
    private func bringBrowseTopIntoView() {
        guard let scroll = pageScroll else { return }
        let wanted = max(0, browseTop - Metrics.paneMargin)
        if pageY > wanted || browseTop - pageY > scroll.contentView.bounds.height * 0.6 {
            scrollPage(to: wanted)
        }
    }

    // MARK: - Trending

    @objc private func refreshAction() { load(refresh: true) }

    @objc private func retryAction() {
        if mode == .results {
            if !lastTerm.isEmpty { search(lastTerm) }
        } else {
            load(refresh: true)
        }
    }

    private func load(refresh: Bool) {
        loadTask?.cancel()
        cancelLoadMore()
        spinner.startAnimation(nil)
        refreshButton.isEnabled = false
        updatedLabel.stringValue = "Loading…"
        if sections.isEmpty {
            trendingState = .loading
            refreshLayoutState()
        }
        loadTask = Task { [weak self] in
            do {
                let found = try await SteamStoreClient.shared.trending(refresh: refresh)
                guard let self, !Task.isCancelled else { return }
                self.loadedAt = Date()
                self.finishLoad()
                self.sections = found
                self.showSections()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.finishLoad()
                if self.sections.isEmpty {
                    self.trendingState = .failed(error.localizedDescription)
                    self.refreshLayoutState()
                    self.updatedLabel.stringValue = ""
                } else {
                    self.updatedLabel.stringValue = "Refresh failed"
                }
            }
        }
    }

    private func finishLoad() {
        loadTask = nil
        spinner.stopAnimation(nil)
        refreshButton.isEnabled = true
        refreshUpdatedLabel()
    }

    private func refreshUpdatedLabel() {
        guard loadTask == nil, let loadedAt else { return }
        let minutes = Int(Date().timeIntervalSince(loadedAt) / 60)
        updatedLabel.stringValue = minutes < 1 ? "Updated just now"
            : minutes == 1 ? "Updated 1 minute ago" : "Updated \(minutes) minutes ago"
    }

    private func showSections() {
        guard !sections.isEmpty else {
            trendingState = .empty
            refreshLayoutState()
            return
        }
        sectionPicker.segmentCount = sections.count
        for (index, section) in sections.enumerated() {
            sectionPicker.setLabel(section.title, forSegment: index)
            sectionPicker.setWidth(0, forSegment: index)
        }
        let index = sections.firstIndex { $0.list == selectedList } ?? 0
        sectionPicker.selectedSegment = index
        selectedList = sections[index].list
        trendingState = .loaded
        fillGrid()
    }

    @objc private func sectionChanged() {
        let index = sectionPicker.selectedSegment
        guard sections.indices.contains(index) else { return }
        selectedList = sections[index].list
        cancelLoadMore()
        fillGrid()
    }

    private var selectedIndex: Int? { sections.firstIndex { $0.list == selectedList } }

    private func fillGrid() {
        cancelTrendingArt()
        trendingGrid.setItems([])
        if let index = selectedIndex { appendCards(sections[index].games) }
        refreshLayoutState()
        if !inDetail, mode == .trending { bringBrowseTopIntoView() }
    }

    private func appendCards(_ games: [TrendingGame]) {
        let cards = games.map { game -> GameCardView in
            let card = makeCard(appID: game.appID, gameName: game.name,
                                displayName: game.name, detail: game.detail ?? "")
            if let image = art[game.appID] {
                card.setArt(image)
            } else if let task = artTask(appID: game.appID, url: game.artURL, card: card) {
                trendingArtTasks.append(task)
            }
            return card
        }
        trendingGrid.append(cards)
    }

    private func makeCard(appID: Int, gameName: String, displayName: String,
                          detail: String) -> GameCardView {
        let card = GameCardView(appID: appID, gameName: gameName,
                                displayName: displayName, detail: detail)
        card.onPress = { [weak self, weak card] in
            if let card { self?.select(card) }
        }
        card.onFocusChange = { [weak self] focused in self?.cardFocusChanged(focused) }
        if let provider = libraryStatusProvider { card.apply(provider(appID)) }
        return card
    }

    // Loads a card's capsule art. The task is cancelled with the others of its grid.
    private func artTask(appID: Int, url: String?, card: GameCardView) -> Task<Void, Never>? {
        guard let url else { return nil }
        return Task { [weak self, weak card] in
            guard let data = await SteamStoreClient.shared.imageData(for: url) else { return }
            guard let self, !Task.isCancelled,
                  let image = StoreArtLoader.decode(data, targetWidth: 520)
            else { return }
            self.art[appID] = image
            card?.setArt(image)
        }
    }

    private func cancelTrendingArt() {
        trendingArtTasks.forEach { $0.cancel() }
        trendingArtTasks = []
    }

    private func cancelResultsArt() {
        resultsArtTasks.forEach { $0.cancel() }
        resultsArtTasks = []
    }

    // MARK: - Load More

    @objc private func loadMoreAction() {
        guard moreTask == nil, let index = selectedIndex, sections[index].hasMore else { return }
        let list = sections[index].list
        let shown = sections[index].games.count
        loadMoreButton.isEnabled = false
        loadMoreSpinner.startAnimation(nil)
        moreTask = Task { [weak self] in
            do {
                let page = try await SteamStoreClient.shared.trendingMore(list, after: shown)
                guard let self, !Task.isCancelled,
                      let index = self.selectedIndex, self.sections[index].list == list,
                      self.sections[index].games.count == shown else { return }
                self.moreTask = nil
                self.loadMoreSpinner.stopAnimation(nil)
                let known = Set(self.sections[index].games.map(\.appID))
                let added = page.games.filter { !known.contains($0.appID) }
                self.sections[index].games += added
                self.sections[index].hasMore = page.hasMore && !page.games.isEmpty
                self.appendCards(added)
                self.loadMoreButton.isEnabled = true
                self.refreshLayoutState()
                NSAccessibility.post(element: self.trendingGrid, notification: .announcementRequested, userInfo: [
                    .announcement: added.count == 1 ? "1 more game" : "\(added.count) more games",
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.moreTask = nil
                self.loadMoreSpinner.stopAnimation(nil)
                self.loadMoreButton.isEnabled = true
                self.updatedLabel.stringValue = "Couldn’t load more"
            }
        }
    }

    private func cancelLoadMore() {
        moreTask?.cancel()
        moreTask = nil
        loadMoreSpinner.stopAnimation(nil)
        loadMoreButton?.isEnabled = true
    }

    // MARK: - Search

    /// Searches LuaTools for `rawTerm` (a name or a Steam app ID) and shows the results
    /// as cards in place of Trending. A newer search, Back or leaving the page cancels
    /// the running one. Ignored while a fetch runs.
    func search(_ rawTerm: String) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { _ = clearSearch(); return }
        guard !fetchControls.isFetching else { return }
        searchTask?.cancel()
        searchTask = nil
        cancelResultsArt()
        if inDetail { closeDetail(restoreScroll: false) }

        lastTerm = term
        mode = .results
        resultsGrid.setItems([])
        resultsState = .loading
        resultsCaption.stringValue = "Results for “\(term)”"
        refreshLayoutState()
        bringBrowseTopIntoView()

        searchTask = Task { [weak self] in
            do {
                let found: [LuaToolsGame]
                if let id = Int(term), id > 0 {
                    found = [LuaToolsGame(id: id, name: term)]
                } else {
                    found = try await LuaToolsClient.search(term)
                }
                guard let self, !Task.isCancelled else { return }
                self.searchTask = nil
                self.showResults(found)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.searchTask = nil
                self.resultsState = .failed(error.localizedDescription)
                self.refreshLayoutState()
            }
        }
    }

    private func showResults(_ found: [LuaToolsGame]) {
        guard !found.isEmpty else {
            resultsState = .empty
            refreshLayoutState()
            announce("No games found.")
            return
        }
        let cards = found.map { game -> GameCardView in
            // An app-ID search has no name yet, only the digits the user typed.
            let idOnly = game.name == String(game.id)
            let card = makeCard(appID: game.id, gameName: game.name,
                                displayName: idOnly ? "Steam app \(game.id)" : game.name,
                                detail: idOnly ? "" : "App \(game.id)")
            if let image = art[game.id] { card.setArt(image) }
            return card
        }
        resultsGrid.setItems(cards)
        resultsState = .loaded
        refreshLayoutState()
        announce(found.count == 1 ? "1 result." : "\(found.count) results.")
        loadResultsArt(for: cards)
    }

    // The store's name and capsule art for each result.
    private func loadResultsArt(for cards: [GameCardView]) {
        let ids = cards.map(\.appID)
        let task = Task { [weak self] in
            let infos = await SteamStoreClient.shared.resolve(appIDs: ids)
            guard let self, !Task.isCancelled else { return }
            for card in cards {
                guard let info = infos[card.appID] else { continue }
                if !info.name.isEmpty, card.gameName == String(card.appID) {
                    card.resolve(name: info.name)
                }
                if let image = self.art[card.appID] {
                    card.setArt(image)
                } else if let task = self.artTask(appID: card.appID, url: info.headerURL, card: card) {
                    self.resultsArtTasks.append(task)
                }
            }
        }
        resultsArtTasks.append(task)
    }

    /// Leaves the search results for Trending. False (and nothing happens) while a
    /// fetch runs, since its game keeps the page.
    @discardableResult
    func clearSearch() -> Bool {
        guard mode == .results else { return true }
        guard !fetchControls.isFetching else { return false }
        endSearch()
        return true
    }

    @objc private func clearSearchAction() {
        if clearSearch() { onSearchEnded?() }
    }

    // Drops the search and its results and shows Trending again.
    private func endSearch() {
        searchTask?.cancel()
        searchTask = nil
        cancelResultsArt()
        if inDetail { closeDetail(restoreScroll: false) }
        resultsGrid.setItems([])
        lastTerm = ""
        mode = .trending
        refreshLayoutState()
        onSearchEnded?()
        // Trending may have been cut short or gone stale while the search was shown.
        let stale = loadedAt.map { Date().timeIntervalSince($0) > Self.staleAfter } ?? true
        if loadTask == nil, view.window != nil, sections.isEmpty || stale { load(refresh: false) }
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: resultsGrid, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: - Detail

    private func select(_ card: GameCardView) {
        // A running fetch keeps its game until it ends or is cancelled.
        guard !fetchControls.isFetching, !inDetail else { return }
        savedScrollY = pageY
        inDetail = true
        let fromTrending = mode == .trending
        backButton.title = fromTrending ? "Back to Trending" : "Back to Results"
        backButton.setAccessibilityLabel(fromTrending ? "Back to the trending list"
                                                      : "Back to the search results")
        applyDetailDRM(nil)
        preview.load(appID: card.appID, fallbackName: card.gameName)
        fetchControls.select(LuaToolsGame(id: card.appID, name: card.gameName))
        applyDetailStatus(libraryStatusProvider?(card.appID) ?? .none)
        refreshLayoutState()
        bringDetailIntoView()
        NSAccessibility.post(element: backButton as Any, notification: .focusedUIElementChanged)
    }

    // Show the Back button (the top of the detail) without hiding more of the page
    // than needed.
    private func bringDetailIntoView() {
        scrollPage(to: max(0, browseTop - Metrics.paneMargin))
    }

    @objc private func backAction() { closeDetail() }

    // Back to the grid, where the user left it.
    private func closeDetail(restoreScroll: Bool = true) {
        guard inDetail, !fetchControls.isFetching else { return }
        preview.cancel()
        fetchControls.clear()
        fetchControls.isAlreadyInLibrary = false
        libraryRow.isHidden = true
        applyDetailDRM(nil)
        inDetail = false
        refreshLayoutState()
        if restoreScroll { scrollPage(to: savedScrollY) }
        let stale = loadedAt.map { Date().timeIntervalSince($0) > Self.staleAfter } ?? false
        if mode == .trending, stale, loadTask == nil, view.window != nil { load(refresh: false) }
    }
}
