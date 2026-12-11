// Import pane
import AppKit
import UniformTypeIdentifiers

private extension ImportPlan {
    var title: String { luaTitle ?? sourceZip.deletingPathExtension().lastPathComponent }
    var isImportable: Bool { mainAppID != nil }

    var summary: String {
        guard let app = mainAppID else {
            return "No app id in the file, can't import"
        }
        var parts = ["App \(app)"]
        if dlcAppIDs.count == 1 { parts.append("1 DLC") }
        else if dlcAppIDs.count > 1 { parts.append("\(dlcAppIDs.count) DLC") }
        let keys = depotKeys.count
        if keys > 0 { parts.append("\(keys) depot key\(keys == 1 ? "" : "s")") }
        return parts.joined(separator: "  ·  ")
    }
}

// Reports when the page leaves or joins a window, so running work (a search, a fetch,
// the success timer) can be cancelled when the user switches panes.
private final class ImportRootView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

// The page's content as one drop target, so files dropped anywhere on the page (over
// the browse grid as well as the strip or review card) are read. The strip and the
// review card still handle drops over themselves.
private final class PageDropView: ImportDropView {
    var onTargetChanged: ((Bool) -> Void)?

    override var isTargeted: Bool { didSet { onTargetChanged?(isTargeted) } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class ImportViewController: NSViewController {
    let store: ConfigStore
    let onConfigChanged: () -> Void
    /// "Show in Apps" in a game's detail (the sidebar switches to Apps).
    var onShowInApps: (() -> Void)? {
        didSet { browser?.onShowInApps = onShowInApps }
    }

    private var dropView: DropZoneView!
    private var statusLabel: NSTextField!
    private var reviewTable: DeletingTableView!
    private var applyButton: NSButton!
    private var pickButton: NSButton!
    private var spinner: NSProgressIndicator!

    private let searchBar = GameSearchBar()
    private var browser: GameBrowserViewController!
    private var sectionCaption: NSTextField!
    private var reviewCard: PaneDropView!
    private var pageDrop: PageDropView!

    // The page scrolls as a whole: the review table sits in the page, sized to all
    // its rows, instead of scrolling inside the page.
    private var pageScroll: NSScrollView!
    private var reviewTableHeight: NSLayoutConstraint!

    private var successView: NSView!
    private var successTitle: NSTextField!
    private var successDetail: NSTextField!

    /// How long the "Imported …" confirmation stays before the page clears itself.
    var successClearDelay: TimeInterval = 4
    private let successClear = DelayedAction()
    /// The confirmation is on screen (and its timer, if any, is running).
    var isShowingSuccess: Bool { successView?.isHidden == false }
    var hasPendingSuccessClear: Bool { successClear.isPending }

    // The "Restart Steam" prompt. It lives on the root, above the page scroll, so it
    // stays on screen after the confirmation clears itself.
    let restartBanner = RestartSteamBanner()
    private var scrollTopToRoot: NSLayoutConstraint!
    private var scrollTopToBanner: NSLayoutConstraint!
    private var isRestartingSteam = false
    // The banner goes away on its own when Steam stops running (it is polled while the
    // page is on screen). Off after a failed relaunch, when Steam is meant to be closed.
    private var hideBannerWhenSteamStops = true
    private var steamWatch: Task<Void, Never>?
    // Third-party DRM per app ID, looked up from the store for the games in review.
    private var drmByAppID: [Int: ExternalDRM] = [:]
    private var drmChecked = Set<Int>()
    private var drmTask: Task<Void, Never>?
    private let restartResultClear = DelayedAction()
    var steamWatchInterval: TimeInterval = 2
    /// How long "Steam restarted." stays before the banner goes away.
    var restartResultDelay: TimeInterval = 2
    var isOfferingRestart: Bool { !restartBanner.isHidden }
    var restartBannerState: RestartSteamBanner.State { restartBanner.state }

    private var footerDivider: NSBox!

    private let art = StoreArtLoader()

    let reviewUndoManager = UndoManager()

    private static let rowHeight: CGFloat = 104

    // Decode at twice the tile width so the art stays sharp on Retina displays.
    private var tileArtWidth: CGFloat {
        ((Self.rowHeight - 2 * GameReviewCell.artInset) * GameReviewCell.artAspect * 2).rounded()
    }

    // Every change to the review list refreshes the "In Review" indicators.
    private var items: [ImportPlan] = [] {
        didSet { browser?.refreshLibraryIndicators() }
    }
    private var isBusy = false
    // A LuaTools download is running; its file lands in loadPlans when it ends.
    private var isFetching = false
    // The search field or a game card has the keyboard, or the /login code field does.
    // Return then belongs to it, so the Import button gives up its Return shortcut.
    private var searchEditing = false
    private var browserHoldsReturn = false
    private var batchGeneration = 0

    private enum Col {
        static let game = NSUserInterfaceItemIdentifier("game")
    }

    init(store: ConfigStore, onConfigChanged: @escaping () -> Void) {
        self.store = store
        self.onConfigChanged = onConfigChanged
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ImportRootView(frame: NSRect(x: 0, y: 0, width: 690, height: 520))
        root.onWindowChange = { [weak self] window in
            guard let self else { return }
            if window == nil {
                // Leaving the page: stop the search, load or fetch, let the confirmation
                // go, and let Return go back to Import in case a field held focus.
                self.browser.pageLeft()
                self.steamWatch?.cancel()
                self.steamWatch = nil
                self.searchEditing = false
                self.browserHoldsReturn = false
                self.updateReturnShortcut()
                if self.isShowingSuccess { self.setState(.empty) }
            } else {
                self.browser.pageShown()
                if self.isOfferingRestart { self.startSteamWatch() }
            }
        }

        browser = GameBrowserViewController()
        browser.onDownload = { [weak self] file in
            self?.loadPlans(from: [file], removeAfterRead: true)
        }
        browser.onFetchingChanged = { [weak self] fetching in
            guard let self else { return }
            self.isFetching = fetching
            self.refreshInputLock()
            // The search field was emptied during the fetch: Trending comes back now.
            if !fetching, self.searchBar.isEmpty, self.browser.isShowingResults {
                self.browser.clearSearch()
            }
        }
        browser.onReturnClaimChanged = { [weak self] claimed in
            self?.browserHoldsReturn = claimed
            self?.updateReturnShortcut()
        }
        browser.onSearchEnded = { [weak self] in self?.searchBar.clear() }
        browser.onShowInApps = onShowInApps
        browser.libraryStatusProvider = { [weak self] appID in
            guard let self else { return .none }
            return LibraryStatus.of(appID: appID, config: self.store.config,
                                    reviewAppIDs: Set(self.items.compactMap(\.mainAppID)))
        }
        addChild(browser)
        let browseView = browser.view
        browseView.translatesAutoresizingMaskIntoConstraints = false

        searchBar.onSearch = { [weak self] term in self?.browser.search(term) }
        searchBar.onClear = { [weak self] in self?.browser.clearSearch() }
        searchBar.onFocusChange = { [weak self] focused in
            self?.searchEditing = focused
            self?.updateReturnShortcut()
        }

        dropView = DropZoneView()
        dropView.isCompact = true
        dropView.translatesAutoresizingMaskIntoConstraints = false
        dropView.onDrop = { [weak self] urls in self?.loadPlans(from: urls) }
        dropView.onActivate = { [weak self] in self?.pickZipAction() }

        pickButton = makeButton(title: "Choose Files…", target: self, action: #selector(pickZipAction))

        spinner = NSProgressIndicator()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Working")

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        sectionCaption = settingsGroupLabel("Add Files")

        reviewCard = PaneDropView()
        reviewCard.translatesAutoresizingMaskIntoConstraints = false
        reviewCard.onDrop = { [weak self] urls in self?.loadPlans(from: urls) }

        reviewTable = DeletingTableView()
        reviewTable.translatesAutoresizingMaskIntoConstraints = false
        reviewTable.onDeleteKey = { [weak self] in self?.removeSelected() }
        reviewTable.usesAlternatingRowBackgroundColors = false
        reviewTable.rowHeight = Self.rowHeight
        reviewTable.allowsMultipleSelection = false
        reviewTable.allowsEmptySelection = true
        reviewTable.style = .inset
        reviewTable.selectionHighlightStyle = .regular
        reviewTable.backgroundColor = .clear
        reviewTable.dataSource = self
        reviewTable.delegate = self
        reviewTable.headerView = nil

        let rowMenu = NSMenu()
        rowMenu.delegate = self
        reviewTable.menu = rowMenu

        let gameCol = NSTableColumn(identifier: Col.game)
        gameCol.resizingMask = .autoresizingMask
        reviewTable.addTableColumn(gameCol)
        reviewTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        // The card is exactly as tall as its rows.
        reviewCard.addSubview(reviewTable)
        reviewTableHeight = reviewTable.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            reviewTable.topAnchor.constraint(equalTo: reviewCard.topAnchor),
            reviewTable.leadingAnchor.constraint(equalTo: reviewCard.leadingAnchor),
            reviewTable.trailingAnchor.constraint(equalTo: reviewCard.trailingAnchor),
            reviewTable.bottomAnchor.constraint(equalTo: reviewCard.bottomAnchor),
            reviewTableHeight,
        ])

        applyButton = makeButton(title: "Import", target: self, action: #selector(applyAction))
        applyButton.keyEquivalent = "\r"
        applyButton.isEnabled = false

        successView = makeSuccessView()
        successView.translatesAutoresizingMaskIntoConstraints = false
        successView.isHidden = true

        footerDivider = NSBox()
        footerDivider.boxType = .separator
        footerDivider.isHidden = true   // layout anchor only; no visible rule
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        let M: CGFloat = Metrics.paneMargin

        // Everything but the Import button lives in a page-wide vertical scroll, so
        // nothing compresses or clips when the content outgrows the window. From the
        // top: the search row, the files (strip or review card), then the browse area.
        let (scroll, page) = makePageScroll()
        pageScroll = scroll
        browser.pageScroll = scroll

        // Top row: search on the left, Choose Files on the right.
        let topRow = NSStackView(views: [searchBar.field, searchBar.button, pickButton])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8
        topRow.setCustomSpacing(16, after: searchBar.button)
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let filesHeader = NSStackView(views: [sectionCaption, statusLabel, spinner])
        filesHeader.orientation = .horizontal
        filesHeader.alignment = .centerY
        filesHeader.spacing = 12
        filesHeader.translatesAutoresizingMaskIntoConstraints = false

        // The strip and the review card share one slot; setState shows whichever applies.
        let filesSlot = NSStackView(views: [dropView, reviewCard])
        filesSlot.orientation = .vertical
        filesSlot.alignment = .leading
        filesSlot.spacing = 0
        filesSlot.translatesAutoresizingMaskIntoConstraints = false

        let content = NSStackView(views: [topRow, filesHeader, filesSlot, browseView])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.setCustomSpacing(18, after: topRow)
        content.setCustomSpacing(26, after: filesSlot)
        content.translatesAutoresizingMaskIntoConstraints = false

        pageDrop = PageDropView()
        pageDrop.onDrop = { [weak self] urls in self?.loadPlans(from: urls) }
        pageDrop.onTargetChanged = { [weak self] targeted in
            guard let self else { return }
            // Same feedback as dropping on the strip or the review card.
            if !self.dropView.isHidden { self.dropView.isTargeted = targeted }
            if !self.reviewCard.isHidden { self.reviewCard.isTargeted = targeted }
        }
        pageDrop.addSubview(content)
        page.addSubview(pageDrop)

        restartBanner.isHidden = true
        restartBanner.onRestart = { [weak self] in self?.restartSteam() }
        restartBanner.onDismiss = { [weak self] in self?.hideRestartBanner() }
        scrollTopToRoot = scroll.topAnchor.constraint(equalTo: root.topAnchor)
        scrollTopToBanner = scroll.topAnchor.constraint(equalTo: restartBanner.bottomAnchor)

        root.addSubview(scroll)
        root.addSubview(restartBanner)
        root.addSubview(successView)
        root.addSubview(footerDivider)
        root.addSubview(applyButton)

        NSLayoutConstraint.activate([
            scrollTopToRoot,
            restartBanner.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            restartBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: M),
            restartBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -M),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            pageDrop.topAnchor.constraint(equalTo: page.topAnchor),
            pageDrop.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            pageDrop.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            pageDrop.bottomAnchor.constraint(equalTo: page.bottomAnchor),

            content.topAnchor.constraint(equalTo: pageDrop.topAnchor, constant: M),
            content.leadingAnchor.constraint(equalTo: pageDrop.leadingAnchor, constant: M),
            content.trailingAnchor.constraint(equalTo: pageDrop.trailingAnchor, constant: -M),
            content.bottomAnchor.constraint(lessThanOrEqualTo: pageDrop.bottomAnchor, constant: -M),

            topRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            filesHeader.widthAnchor.constraint(equalTo: content.widthAnchor),
            filesSlot.widthAnchor.constraint(equalTo: content.widthAnchor),
            browseView.widthAnchor.constraint(equalTo: content.widthAnchor),
            dropView.widthAnchor.constraint(equalTo: filesSlot.widthAnchor),
            reviewCard.widthAnchor.constraint(equalTo: filesSlot.widthAnchor),
            dropView.heightAnchor.constraint(equalToConstant: 72),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: applyButton.topAnchor, constant: -12),

            applyButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -M),
            applyButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -M),

            successView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            successView.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -20),
            successView.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: M),
            successView.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -M),
        ])

        view = root
        setState(.empty)
    }

    private func makeSuccessView() -> NSView {
        let glyph = NSImageView()
        glyph.image = NSImage(systemSymbolName: "checkmark.circle.fill",
                              accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 44, weight: .regular)
        glyph.contentTintColor = .systemGreen
        glyph.setAccessibilityElement(false)

        successTitle = NSTextField(labelWithString: "")
        successTitle.font = Typography.largeTitle
        successTitle.textColor = .labelColor
        successTitle.alignment = .center

        successDetail = NSTextField(labelWithString: "")
        successDetail.font = Typography.body
        successDetail.textColor = Colors.secondaryText
        successDetail.alignment = .center

        let importMore = makeButton(title: "Import More", target: self,
                                    action: #selector(successImportMore))
        importMore.keyEquivalent = "\r"

        let stack = NSStackView(views: [glyph, successTitle, successDetail, importMore])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(12, after: glyph)
        stack.setCustomSpacing(20, after: successDetail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    @objc private func successImportMore() { setState(.empty) }

    // The confirmation has been up long enough: back to the normal page. The page fades
    // in unless Reduce Motion is on.
    private func autoClearSuccess() {
        guard isShowingSuccess else { return }
        setState(.empty)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        pageScroll.alphaValue = 0
        applyButton.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            pageScroll.animator().alphaValue = 1
            applyButton.animator().alphaValue = 1
        }
    }

    func pickZip() { pickZipAction() }

    @objc private func pickZipAction() {
        guard !isBusy, !isFetching else { NSSound.beep(); return }
        successClear.cancel()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        let types = ["zip", "lua"].compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty { panel.allowedContentTypes = types }
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            loadPlans(from: panel.urls)
        }
    }

    private func loadPlans(from urls: [URL], removeAfterRead: Bool = false) {
        // Temporary downloads must not outlive an early return.
        let discard = {
            if removeAfterRead { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        }
        guard !isBusy, !isFetching, !urls.isEmpty else { discard(); return }
        successClear.cancel()
        let sources = urls.filter {
            ["zip", "lua"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath
        }
        guard !sources.isEmpty else { discard(); return }

        if items.isEmpty { ZipImporter.sweepStaleExtractDirs() }

        let noun = sources.count == 1 ? "file" : "\(sources.count) files"
        setBusy(true, status: "Reading \(noun)…")

        let generation = batchGeneration

        Task {
            var loaded: [ImportPlan] = []
            var failures: [String] = []
            for src in sources {
                do {
                    let ext = src.pathExtension.lowercased()
                    let plans = try await Task.detached {
                        if ext == "lua" {
                            return [try ZipImporter.buildPlan(fromLua: src)]
                        } else if src.hasDirectoryPath {
                            return try ZipImporter.buildPlans(fromFolder: src)
                        } else {
                            return try ZipImporter.buildPlans(from: src)
                        }
                    }.value
                    loaded.append(contentsOf: plans)
                } catch {
                    failures.append("\(src.lastPathComponent): \(error.localizedDescription)")
                }
                if removeAfterRead { try? FileManager.default.removeItem(at: src) }
            }
            self.setBusy(false, status: nil)
            if self.batchGeneration != generation {
                for plan in loaded { ZipImporter.cleanup(plan.extractDir) }
                return
            }
            self.appendLoadedPlans(loaded, failures: failures)
        }
    }

    private func appendLoadedPlans(_ plans: [ImportPlan], failures: [String]) {
        var existingApps = Set(items.compactMap(\.mainAppID))
        for plan in plans {
            if let app = plan.mainAppID, !existingApps.insert(app).inserted {
                continue
            }
            items.append(plan)
        }
        reloadReview()
        repushCachedArt()
        refreshActionBar()
        setState(items.isEmpty ? .empty : .review)
        resolveArt(for: plans)
        loadReviewDRM()
        // The review card is at the top of the page: show it, whatever the user was
        // looking at below (a dropped file, a fetched ZIP).
        if !plans.isEmpty { scrollToTop() }
        // The user's next step is Import: don't leave Return stuck in a search field.
        if searchEditing { view.window?.makeFirstResponder(nil) }

        let importable = items.filter { $0.isImportable }.count
        let skipped = items.count - importable
        var status = importable == 1 ? "1 game ready to import" : "\(importable) games ready to import"
        if skipped > 0 { status += "  ·  \(skipped) skipped (no app id)" }
        setStatus(status, tint: .labelColor)
        announce(status)

        if !failures.isEmpty {
            presentAlert("Couldn’t read some files",
                         failures.joined(separator: "\n"), style: .warning)
        }
    }

    private func resolveArt(for plans: [ImportPlan]) {
        let ids = plans.compactMap { $0.mainAppID }.filter { $0 > 0 }
        guard !ids.isEmpty else { return }
        art.load(ids, artWidth: tileArtWidth,
                 onName: { [weak self] id, name in self?.applyToRows(appID: id) { $0.setName(name) } },
                 onArt:  { [weak self] id, image in self?.applyToRows(appID: id) { $0.setArt(image) } })
    }

    private func applyToRows(appID: Int, _ apply: (GameReviewCell) -> Void) {
        for row in items.indices where items[row].mainAppID == appID {
            guard row < reviewTable.numberOfRows,
                  let cell = reviewTable.view(atColumn: 0, row: row, makeIfNecessary: false)
                    as? GameReviewCell else { continue }
            apply(cell)
        }
    }

    /// Looks up third-party DRM for the importable games in review (at most 20, to
    /// stay within Steam's rate limit) and badges their rows. Informs only: a failed
    /// lookup shows nothing and never blocks the import.
    private func loadReviewDRM() {
        drmTask?.cancel()
        var seen = Set<Int>()
        let ids = items.filter { $0.isImportable }.compactMap(\.mainAppID)
            .filter { $0 > 0 && !drmChecked.contains($0) && seen.insert($0).inserted }
            .prefix(20)
        guard !ids.isEmpty else { drmTask = nil; return }
        drmTask = Task { [weak self, ids = Array(ids)] in
            for appID in ids {
                guard !Task.isCancelled else { return }
                let drm = await SteamStoreClient.shared.drm(appID: appID)
                guard let self, !Task.isCancelled else { return }
                self.drmChecked.insert(appID)
                if let drm {
                    self.drmByAppID[appID] = drm
                    self.applyToRows(appID: appID) { $0.setDRM(drm) }
                }
            }
        }
    }

    private func resetReviewDRM() {
        drmTask?.cancel()
        drmTask = nil
        drmByAppID = [:]
        drmChecked = []
    }

    private func repushCachedArt() {
        for row in items.indices {
            guard let id = items[row].mainAppID,
                  row < reviewTable.numberOfRows,
                  let cell = reviewTable.view(atColumn: 0, row: row, makeIfNecessary: false)
                    as? GameReviewCell else { continue }
            if let name = art.name(for: id) { cell.setName(name) }
            if let image = art.image(for: id) { cell.setArt(image) }
        }
    }

    private func setBusy(_ busy: Bool, status: String?) {
        isBusy = busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        browser.setImporterBusy(busy)
        refreshInputLock()
        if let status { setStatus(status, tint: .secondaryLabelColor); announce(status) }
    }

    private func setStatus(_ text: String, tint: NSColor) {
        statusLabel.stringValue = text
        statusLabel.textColor = tint
    }

    private func announce(_ text: String) {
        NSAccessibility.post(
            element: statusLabel as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private enum Pane { case empty, review, success }

    private func setState(_ newPane: Pane) {
        let empty = newPane == .empty
        let review = newPane == .review
        let success = newPane == .success
        let wasSuccess = isShowingSuccess

        // Any other state (a drop, a fetch, Import More, leaving the page) ends the
        // confirmation's timer.
        if !success { successClear.cancel() }
        if success { view.window?.makeFirstResponder(nil) }
        sectionCaption.stringValue = review ? "Review" : "Add Files"
        pageScroll.alphaValue = 1
        applyButton.alphaValue = 1
        pageScroll.isHidden = success
        dropView.isHidden = !empty
        reviewCard.isHidden = !review
        successView.isHidden = !success
        applyButton.isHidden = success
        // Coming back from the confirmation, the page starts at its top again.
        if wasSuccess && !success { scrollToTop() }
    }

    private func scrollToTop() {
        pageScroll.contentView.scroll(to: .zero)
        pageScroll.reflectScrolledClipView(pageScroll.contentView)
    }

    // Dropped files, Choose Files and Import wait while files are being read
    // or applied, or while a download is on its way to the review list.
    private func refreshInputLock() {
        let locked = isBusy || isFetching
        pickButton.isEnabled = !locked
        dropView.isEnabled = !locked
        reviewCard.isEnabled = !locked
        pageDrop.isEnabled = !locked
        searchBar.isEnabled = !isFetching
        refreshActionBar()
    }

    // Return runs the search field's own action, or presses the focused game card.
    // While either (or the /login code field) has the keyboard, the Import button gives
    // up its Return shortcut, so Return can't trigger Import from there.
    private func updateReturnShortcut() {
        applyButton.keyEquivalent = (searchEditing || browserHoldsReturn) ? "" : "\r"
    }

    private func refreshActionBar() {
        applyButton.isEnabled = items.contains { $0.isImportable } && !isBusy && !isFetching
    }

    func showSuccess(games: Int, dlc: Int) {
        let headline = "Imported \(games) game\(games == 1 ? "" : "s")"
        successTitle.stringValue = headline
        successTitle.setAccessibilityLabel(headline)
        if dlc > 0 {
            successDetail.stringValue = "\(dlc) DLC added"
            successDetail.isHidden = false
        } else {
            successDetail.stringValue = ""
            successDetail.isHidden = true
        }
        setStatus("", tint: .secondaryLabelColor)
        setState(.success)
        announce(dlc > 0 ? "\(headline), \(dlc) DLC added" : headline)
        // The confirmation clears itself after a few seconds.
        successClear.schedule(after: successClearDelay) { [weak self] in
            self?.autoClearSuccess()
        }
    }

    // MARK: restart Steam

    /// Whether to offer a Steam restart after importing `games`. Steam reads the new
    /// games only at start-up, so the offer is made only when Steam is running; if it
    /// isn't, its next launch picks them up.
    /// T4: return false here when the dylib reports it applied the import live.
    func shouldOfferRestart(after games: Int) -> Bool {
        games > 0 && SteamLauncher.isSteamRunning()
    }

    func showRestartBanner() {
        // A restart under way owns the banner; a second import must not reset it.
        guard !isRestartingSteam else { return }
        restartResultClear.cancel()
        hideBannerWhenSteamStops = true
        restartBanner.setState(.offer)
        setRestartBannerVisible(true)
        announce(RestartSteamBanner.offerText)
        startSteamWatch()
    }

    func hideRestartBanner() {
        restartResultClear.cancel()
        steamWatch?.cancel()
        steamWatch = nil
        setRestartBannerVisible(false)
    }

    private func setRestartBannerVisible(_ visible: Bool) {
        restartBanner.isHidden = !visible
        scrollTopToRoot.isActive = !visible
        scrollTopToBanner.isActive = visible
    }

    private func startSteamWatch() {
        steamWatch?.cancel()
        steamWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.steamWatchInterval else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, interval) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.hideBannerIfSteamStopped()
            }
        }
    }

    func hideBannerIfSteamStopped() {
        guard isOfferingRestart, !isRestartingSteam, hideBannerWhenSteamStops,
              !SteamLauncher.isSteamRunning() else { return }
        hideRestartBanner()
    }

    private func restartSteam() {
        guard !isRestartingSteam else { return }
        isRestartingSteam = true
        restartResultClear.cancel()
        restartBanner.setState(.restarting)
        announce(RestartSteamBanner.restartingText)
        Task {
            let result = await SteamLauncher.restart()
            self.isRestartingSteam = false
            self.finishRestart(result)
        }
    }

    private func finishRestart(_ result: SteamRestartResult) {
        switch result {
        case .notRunning:
            // Steam was closed by hand before the restart began: nothing left to offer.
            hideRestartBanner()
        case .restarted:
            restartBanner.setState(.restarted)
            announce(result.message)
            restartResultClear.schedule(after: restartResultDelay) { [weak self] in
                self?.hideRestartBanner()
            }
        case .didNotQuit, .launchFailed:
            hideBannerWhenSteamStops = result == .didNotQuit
            restartBanner.setState(.failed(result.message))
            announce(result.message)
        }
    }

    // MARK: review table sizing

    // The table lives in the page scroll, not its own, so it is given the height of
    // all its rows.
    private func reloadReview() {
        reviewTable.reloadData()
        reviewTableHeight.constant = items.isEmpty
            ? 0 : reviewTable.rect(ofRow: items.count - 1).maxY
    }

    override func cancelOperation(_ sender: Any?) {
        // A running fetch is cancelled first, then an open game closes, then the review clears.
        if browser.handleEscape() { return }
        guard !isBusy, !items.isEmpty else { return }
        batchGeneration += 1
        for item in items { ZipImporter.cleanup(item.extractDir) }
        items.removeAll()
        resetReviewDRM()
        reviewUndoManager.removeAllActions()
        reloadReview()
        refreshActionBar()
        setState(.empty)
        setStatus("Cleared.", tint: .secondaryLabelColor)
        announce("Cleared")
    }

    @objc private func applyAction() {
        guard !isBusy else { return }
        let selected = items.filter { $0.isImportable }
        guard !selected.isEmpty else { return }

        setBusy(true, status: "Applying import…")

        let allManifests = selected.flatMap(\.manifestFiles)
        let plans = selected
        Task {
            let copyResult: Result<Int, Error>
            do {
                copyResult = .success(
                    try await Task.detached { try ZipImporter.copyManifests(allManifests) }.value)
            } catch {
                copyResult = .failure(error)
            }

            self.setBusy(false, status: nil)

            switch copyResult {
            case .failure(let error):
                self.refreshActionBar()
                presentAlert("Import failed", error.localizedDescription, style: .warning)
            case .success:
                do {
                    var dlcTotal = 0
                    try self.store.mutate { cfg in
                        for plan in plans {
                            _ = ZipImporter.merge(plan, into: &cfg)
                            dlcTotal += plan.dlcAppIDs.count
                        }
                    }
                    self.onConfigChanged()
                    self.browser.refreshLibraryIndicators()

                    let g = plans.count
                    self.batchGeneration += 1
                    for item in self.items { ZipImporter.cleanup(item.extractDir) }
                    self.items.removeAll()
                    self.resetReviewDRM()
                    self.reviewUndoManager.removeAllActions()
                    self.reloadReview()
                    self.refreshActionBar()
                    self.showSuccess(games: g, dlc: dlcTotal)
                    if self.shouldOfferRestart(after: g) { self.showRestartBanner() }
                } catch {
                    Task.detached { ZipImporter.removeCopiedManifests(allManifests) }
                    self.refreshActionBar()
                    presentAlert("Import failed", error.localizedDescription, style: .warning)
                }
            }
        }
    }

    // MARK: remove

    private func removeRow(_ row: Int) {
        guard row >= 0, row < items.count else { return }
        let removed = items[row]
        items.remove(at: row)

        reviewUndoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.insertItem(removed, at: min(row, target.items.count))
            }
        }
        reviewUndoManager.setActionName("Remove Game")

        reloadReviewKeepingArt()
        if items.isEmpty { setStatus("", tint: .secondaryLabelColor) }
    }

    private func insertItem(_ item: ImportPlan, at row: Int) {
        items.insert(item, at: row)

        reviewUndoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                guard let back = target.items.firstIndex(where: {
                    $0.planID == item.planID
                }) else { return }
                target.items.remove(at: back)
                target.reloadReviewKeepingArt()
            }
        }
        reviewUndoManager.setActionName("Remove Game")

        reloadReviewKeepingArt()
        resolveArt(for: [item])
    }

    private func reloadReviewKeepingArt() {
        reloadReview()
        repushCachedArt()
        refreshActionBar()
        setState(items.isEmpty ? .empty : .review)
    }

    @objc private func ctxRemove(_ sender: NSMenuItem) {
        removeRow(sender.tag)
    }

    private func removeItem(withPlanID id: UUID) {
        guard let row = items.firstIndex(where: { $0.planID == id }) else { return }
        removeRow(row)
    }

    @objc private func removeSelected() {
        removeRow(reviewTable.selectedRow)
    }
}

// MARK: - Review table data source / delegate

extension ImportViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let item = items[row]

        let id = GameReviewCell.reuseID(for: Self.rowHeight)
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GameReviewCell)
            ?? GameReviewCell(identifier: id, rowHeight: Self.rowHeight)
        let cachedImage = item.mainAppID.flatMap { art.image(for: $0) }
        let cachedName = item.mainAppID.flatMap { art.name(for: $0) }
        cell.configure(
            appID: item.mainAppID,
            title: item.title,
            summary: item.summary,
            importable: item.isImportable,
            cachedName: cachedName,
            cachedImage: cachedImage,
            drm: item.mainAppID.flatMap { drmByAppID[$0] })
        let planID = item.planID
        cell.onRemove = { [weak self] in self?.removeItem(withPlanID: planID) }
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        row >= 0 && row < items.count
    }

}

// MARK: - Row context menu

extension ImportViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = reviewTable.clickedRow
        if row >= 0, row < items.count {
            let remove = NSMenuItem(title: "Remove",
                                    action: #selector(ctxRemove(_:)), keyEquivalent: "")
            remove.tag = row
            remove.target = self
            menu.addItem(remove)
        }
    }
}
