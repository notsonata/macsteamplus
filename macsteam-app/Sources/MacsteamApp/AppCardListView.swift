// Apps page: the games macSteam+ unlocks, as the same grid of capsule cards as
// Trending. A card opens its detail in place (store preview, unlocked DLC, Remove);
// Play starts the game through Steam. Delete and the context menu remove games.
import AppKit

// A game or orphan DLC shown as a card, with the DLC nested under it.
private struct AppEntry {
    let appID: Int
    var dlc: [Int]
}

enum NotActiveChoice {
    case openSetup, launchAnyway, cancel
}

// The grid's keyboard focus. Cards don't take focus themselves, so Tab enters the grid
// once instead of stopping at every card.
@MainActor
private final class AppGridContainer: NSView, NSMenuItemValidation {
    enum Direction { case left, right, up, down }

    let grid = AdaptiveGridView()
    var onMove: ((Direction, _ extend: Bool) -> Void)?
    var onOpen: (() -> Void)?
    var onPlay: (() -> Void)?
    var onDelete: (() -> Void)?
    var onSelectAll: (() -> Void)?
    var onKeyboardFocus: (() -> Void)?
    var canRemove: (() -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Games")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // Tabbing in selects the first card so there is something to act on; a click
        // on a card makes its own selection.
        if accepted, window?.keyViewSelectionDirection != .directSelection { onKeyboardFocus?() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        let extend = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 123: onMove?(.left, extend)
        case 124: onMove?(.right, extend)
        case 125: onMove?(.down, extend)
        case 126: onMove?(.up, extend)
        case 36, 76:
            // Return opens the game; Command-Return plays it.
            if event.modifierFlags.contains(.command) { onPlay?() } else { onOpen?() }
        default:
            if event.charactersIgnoringModifiers == " " {
                onOpen?()
            } else if deleteKeyCodes.contains(event.keyCode) {
                onDelete?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func selectAll(_ sender: Any?) { onSelectAll?() }

    // File > Remove (Cmd-Delete) routes here via the responder chain.
    @objc func removeApps(_ sender: Any?) { onDelete?() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(removeApps(_:)) { return canRemove?() ?? false }
        return true
    }
}

@MainActor
final class AppCardListView: NSView {
    var performRemoval: ((_ ids: [Int]) -> Bool)?
    var confirmRemoval: ((_ removed: [Int]) -> Bool)?
    /// Switches the sidebar to Steam Setup (from the "macSteam+ isn't active" alert).
    var onOpenSteamSetup: (() -> Void)?

    /// Tests and screenshot hooks replace these so no alert shows and nothing launches.
    var steamStatus: @Sendable () -> SteamInstaller.Status = { SteamInstaller.status() }
    var askNotActive: (SteamInstaller.Status, String) -> NotActiveChoice = { status, name in
        let alert = AppCardListView.makeNotActiveAlert(status: status, gameName: name)
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return .openSetup
        case .alertSecondButtonReturn: return .launchAnyway
        default:                       return .cancel
        }
    }

    private let store: ConfigStore
    private let library: SteamLibraryCache
    private let art = StoreArtLoader()
    private var resolvedNames: [Int: String] = [:]

    private var entries: [AppEntry] = []
    private var entryByID: [Int: AppEntry] = [:]
    private var cards: [Int: AppCardView] = [:]
    private var visibleIDs: [Int] = []
    private var query = ""

    private var selection: Set<Int> = []
    private var anchorID: Int?

    private let searchField = NSSearchField()
    private let infoLabel = NSTextField(labelWithString: "")
    private var header: NSStackView!
    private var emptyState: EmptyStateView!
    private var noResults: EmptyStateView!
    private let gridContainer = AppGridContainer()
    private var grid: AdaptiveGridView { gridContainer.grid }
    private let detail = AppDetailView()
    private let contextMenu = NSMenu()

    private var pageScroll: NSScrollView!
    private var gridScrollY: CGFloat = 0
    private var detailAppID: Int?
    private var inDetail: Bool { detailAppID != nil }

    private var feedbackToken = 0
    private var softRefreshPending = false
    private var isChecking = false

    private var appIDs: [Int] { store.config.apps }

    init(store: ConfigStore, library: SteamLibraryCache = .shared) {
        self.store = store
        self.library = library
        super.init(frame: NSRect(x: 0, y: 0, width: 690, height: 560))
        build()
        reloadEntries()
        resolveAll()
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - Layout

    private func build() {
        searchField.placeholderString = "Filter games"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("Filter games")
        searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        infoLabel.font = Typography.caption
        infoLabel.textColor = Colors.secondaryText
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.setAccessibilityLabel("Status")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        header = NSStackView(views: [searchField, spacer, infoLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.setHuggingPriority(.init(1), for: .horizontal)

        emptyState = EmptyStateView(symbol: "square.stack.3d.up",
                                    prompt: "No games yet",
                                    hint: "Import a game to add it.")
        emptyState.edgeInsets = NSEdgeInsets(top: 60, left: 0, bottom: 40, right: 0)
        noResults = EmptyStateView(symbol: "magnifyingglass",
                                   prompt: "No matching games",
                                   hint: "Try a different name or app ID.")
        noResults.edgeInsets = NSEdgeInsets(top: 60, left: 0, bottom: 40, right: 0)

        grid.minItemWidth = CapsuleCardView.minWidth
        grid.spacing = 14
        grid.itemHeight = CapsuleCardView.height(forWidth:)

        gridContainer.onMove = { [weak self] direction, extend in self?.move(direction, extend: extend) }
        gridContainer.onOpen = { [weak self] in self?.openSelected() }
        gridContainer.onPlay = { [weak self] in self?.playSelected() }
        gridContainer.onDelete = { [weak self] in self?.removeSelected() }
        gridContainer.onSelectAll = { [weak self] in self?.selectAllVisible() }
        gridContainer.onKeyboardFocus = { [weak self] in self?.selectFirstIfNone() }
        gridContainer.canRemove = { [weak self] in !(self?.selection.isEmpty ?? true) }

        contextMenu.delegate = self

        detail.isHidden = true
        detail.onBack = { [weak self] in self?.closeDetail() }
        detail.onPlay = { [weak self] id in self?.play(appID: id) }
        detail.onInstall = { [weak self] id in self?.install(appID: id) }
        detail.onRemove = { [weak self] ids in self?.remove(ids) }

        let stack = NSStackView(views: [header, emptyState, noResults, gridContainer, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let page = makePageScroll()
        pageScroll = page.scroll
        page.document.addSubview(stack)
        addSubview(pageScroll)

        let M = Metrics.paneMargin
        NSLayoutConstraint.activate([
            pageScroll.topAnchor.constraint(equalTo: topAnchor),
            pageScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            pageScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            pageScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: page.document.topAnchor, constant: M),
            stack.leadingAnchor.constraint(equalTo: page.document.leadingAnchor, constant: M),
            stack.trailingAnchor.constraint(equalTo: page.document.trailingAnchor, constant: -M),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: page.document.bottomAnchor, constant: -M),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyState.widthAnchor.constraint(equalTo: stack.widthAnchor),
            noResults.widthAnchor.constraint(equalTo: stack.widthAnchor),
            gridContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    // MARK: - Page lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else {
            pageLeft()
            return
        }
        // Coming back from Steam (after an install, say) re-reads the libraries.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey),
            name: NSWindow.didBecomeKeyNotification, object: window)
        refreshLibrary()
    }

    @objc private func windowBecameKey() { refreshLibrary() }

    private func refreshLibrary() {
        library.refresh { [weak self] in self?.applyInstallStates() }
    }

    // Leaving the page stops the preview's loads and returns to the grid.
    private func pageLeft() {
        guard inDetail else { return }
        closeDetail()
    }

    override func cancelOperation(_ sender: Any?) {
        if inDetail { closeDetail() }
    }

    /// Re-reads the config after an import or removal elsewhere.
    func refresh() {
        reloadEntries()
        resolveAll()
        if window != nil { refreshLibrary() }
    }

    // MARK: - Model

    // A DLC nests only when its parent is also listed; an orphan stays top-level and
    // removable. List order is preserved so the main app stays first.
    private func rebuildEntries() {
        var byID: [Int: AppEntry] = [:]
        var order: [Int] = []

        for id in appIDs where !isNestableDLC(id) {
            byID[id] = AppEntry(appID: id, dlc: [])
            order.append(id)
        }
        for id in appIDs where isNestableDLC(id) {
            if let parent = store.config.appParents[id], byID[parent] != nil {
                byID[parent]?.dlc.append(id)
            } else {
                byID[id] = AppEntry(appID: id, dlc: [])
                order.append(id)
            }
        }
        entries = order.compactMap { byID[$0] }
        entryByID = byID
    }

    private func isNestableDLC(_ id: Int) -> Bool {
        guard let parent = store.config.appParents[id] else { return false }
        return appIDs.contains(parent)
    }

    private func isDLC(_ id: Int) -> Bool { store.config.appParents[id] != nil }

    // Store name, then persisted lua name, then bare id, so unresolved ids still read.
    func displayName(for appID: Int) -> String {
        if let n = art.name(for: appID) { return n }
        if let n = resolvedNames[appID] { return n }
        if let n = store.config.appNames[appID], !n.isEmpty { return n }
        return "App \(appID)"
    }

    // DLC count nested under a base game, for the removal confirmation copy.
    func dlcCount(for appID: Int) -> Int { entryByID[appID]?.dlc.count ?? 0 }

    private func detailText(for entry: AppEntry) -> String {
        var parts: [String] = []
        if isDLC(entry.appID) {
            parts.append("DLC")
        } else {
            if !entry.dlc.isEmpty { parts.append("\(entry.dlc.count) DLC") }
            if let state = library.state(for: entry.appID) { parts.append(state.label) }
        }
        return parts.joined(separator: " · ")
    }

    private func cardAction(for appID: Int) -> AppCardAction {
        AppCardAction.action(isDLC: isDLC(appID), state: library.state(for: appID))
    }

    // MARK: - Grid

    private func reloadEntries() {
        rebuildEntries()
        for (id, card) in cards {
            guard let entry = entryByID[id] else { continue }
            card.setTexts(name: displayName(for: id), detail: detailText(for: entry))
            card.setAction(cardAction(for: id))
        }
        cards = cards.filter { entryByID[$0.key] != nil }
        selection = selection.filter { entryByID[$0] != nil }
        if let a = anchorID, entryByID[a] == nil { anchorID = nil }
        rebuildGrid()
    }

    private func matches(_ entry: AppEntry, _ query: String) -> Bool {
        let q = query.lowercased()
        func hit(_ id: Int) -> Bool {
            displayName(for: id).lowercased().contains(q) || String(id).contains(q)
        }
        return hit(entry.appID) || entry.dlc.contains(where: hit)
    }

    private func rebuildGrid() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let shown = trimmed.isEmpty ? entries : entries.filter { matches($0, trimmed) }
        visibleIDs = shown.map(\.appID)
        let items = shown.map { card(for: $0) }
        grid.setItems(items)
        for (id, card) in cards { card.isSelected = selection.contains(id) }
        updateVisibility()
        updateInfo()
    }

    private func card(for entry: AppEntry) -> AppCardView {
        if let existing = cards[entry.appID] { return existing }
        let id = entry.appID
        let card = AppCardView(appID: id, name: displayName(for: id), detail: detailText(for: entry))
        card.setAction(cardAction(for: id))
        if let image = art.image(for: id) { card.setArt(image) }
        card.isSelected = selection.contains(id)
        card.menu = contextMenu
        card.onOpen = { [weak self] in self?.open(id) }
        card.onSelectClick = { [weak self] flags in self?.selectClick(id, flags) }
        card.onContextClick = { [weak self] in self?.contextClick(id) }
        card.onPlayOrInstall = { [weak self] in self?.playOrInstall(id) }
        card.onRemove = { [weak self] in
            guard let self else { return }
            self.remove([id])
        }
        cards[id] = card
        return card
    }

    private func updateVisibility() {
        let hasApps = !entries.isEmpty
        let noMatches = hasApps && visibleIDs.isEmpty
        header.isHidden = inDetail || !hasApps
        emptyState.isHidden = inDetail || hasApps
        noResults.isHidden = inDetail || !noMatches
        gridContainer.isHidden = inDetail || visibleIDs.isEmpty
        detail.isHidden = !inDetail
    }

    private func updateInfo() {
        let games = entries.count
        let dlc = entries.reduce(0) { $0 + $1.dlc.count }
        var text = games == 1 ? "1 game" : "\(games) games"
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            text = "\(visibleIDs.count) of \(text)"
        } else if dlc > 0 {
            text += " · \(dlc) DLC"
        }
        infoLabel.stringValue = text
    }

    // Library state or a name arrived: refresh the cards without rebuilding the grid.
    private func applyInstallStates() {
        for (id, card) in cards {
            guard let entry = entryByID[id] else { continue }
            card.setTexts(name: displayName(for: id), detail: detailText(for: entry))
            card.setAction(cardAction(for: id))
        }
        refreshDetail()
    }

    // MARK: - Store resolution

    private func resolveAll() {
        art.load(entries.map(\.appID), artWidth: 460,
                 onName: { [weak self] id, _ in self?.nameResolved(id) },
                 onArt: { [weak self] id, image in self?.cards[id]?.setArt(image) })
    }

    private func nameResolved(_ id: Int) {
        if let card = cards[id], let entry = entryByID[id] {
            card.setTexts(name: displayName(for: id), detail: detailText(for: entry))
        }
        scheduleSoftRefresh()
    }

    // Many names arrive at once; rebuild the filter and the detail once per pass.
    private func scheduleSoftRefresh() {
        guard !softRefreshPending else { return }
        softRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.softRefreshPending = false
            if !self.query.trimmingCharacters(in: .whitespaces).isEmpty, !self.inDetail { self.rebuildGrid() }
            self.refreshDetail()
        }
    }

    private func resolveDLCNames(of entry: AppEntry) {
        let missing = entry.dlc.filter {
            resolvedNames[$0] == nil && (store.config.appNames[$0] ?? "").isEmpty
        }
        guard !missing.isEmpty else { return }
        Task { [weak self] in
            let infos = await SteamStoreClient.shared.resolve(appIDs: missing)
            guard let self else { return }
            for (id, info) in infos where !info.name.isEmpty { self.resolvedNames[id] = info.name }
            self.scheduleSoftRefresh()
        }
    }

    // MARK: - Selection

    private func setSelection(_ ids: Set<Int>, anchor: Int?) {
        selection = ids
        anchorID = anchor
        for (id, card) in cards { card.isSelected = ids.contains(id) }
    }

    private func focusGrid() {
        guard let window, window.firstResponder !== gridContainer else { return }
        window.makeFirstResponder(gridContainer)
    }

    private func selectClick(_ id: Int, _ flags: NSEvent.ModifierFlags) {
        focusGrid()
        cursorID = id
        if flags.contains(.shift), let anchor = anchorID,
           let from = visibleIDs.firstIndex(of: anchor), let to = visibleIDs.firstIndex(of: id) {
            setSelection(Set(visibleIDs[min(from, to)...max(from, to)]), anchor: anchor)
        } else if flags.contains(.command) {
            var next = selection
            if !next.insert(id).inserted { next.remove(id) }
            setSelection(next, anchor: id)
        } else {
            setSelection([id], anchor: id)
        }
    }

    private func contextClick(_ id: Int) {
        focusGrid()
        cursorID = id
        if !selection.contains(id) { setSelection([id], anchor: id) }
    }

    private func selectFirstIfNone() {
        guard selection.isEmpty, let first = visibleIDs.first else { return }
        setSelection([first], anchor: first)
    }

    private func selectAllVisible() {
        setSelection(Set(visibleIDs), anchor: anchorID ?? visibleIDs.first)
    }

    private func move(_ direction: AppGridContainer.Direction, extend: Bool) {
        guard !visibleIDs.isEmpty else { return }
        let columns = grid.columnCount
        let current = cursorIndex() ?? -1
        var next: Int
        switch direction {
        case .left:  next = current - 1
        case .right: next = current + 1
        case .up:    next = current - columns
        case .down:  next = current + columns
        }
        if current < 0 { next = 0 }
        next = min(max(next, 0), visibleIDs.count - 1)
        let id = visibleIDs[next]
        if extend, let anchor = anchorID, let from = visibleIDs.firstIndex(of: anchor) {
            setSelection(Set(visibleIDs[min(from, next)...max(from, next)]), anchor: anchor)
            cursorID = id
        } else {
            setSelection([id], anchor: id)
            cursorID = id
        }
        if let card = cards[id] { card.scrollToVisible(card.bounds.insetBy(dx: 0, dy: -Metrics.paneMargin)) }
        NSAccessibility.post(element: cards[id] ?? gridContainer, notification: .focusedUIElementChanged)
    }

    // The card the keyboard is on: the last one moved to, else the lone selected card.
    private var cursorID: Int?

    private func cursorIndex() -> Int? {
        if let id = cursorID, selection.contains(id), let i = visibleIDs.firstIndex(of: id) { return i }
        if selection.count == 1, let id = selection.first { return visibleIDs.firstIndex(of: id) }
        return nil
    }

    // MARK: - Detail

    private func open(_ appID: Int) {
        guard let entry = entryByID[appID] else { return }
        gridScrollY = pageScroll.contentView.bounds.origin.y
        setSelection([appID], anchor: appID)
        cursorID = appID
        detailAppID = appID
        detail.show(model(for: entry))
        updateVisibility()
        resolveDLCNames(of: entry)
        pageScroll.contentView.scroll(to: .zero)
        pageScroll.reflectScrolledClipView(pageScroll.contentView)
        window?.makeFirstResponder(detail.backButton)
    }

    private func openSelected() {
        guard let id = cursorID.flatMap({ selection.contains($0) ? $0 : nil }) ?? selection.first,
              selection.count == 1 else { NSSound.beep(); return }
        open(id)
    }

    private func model(for entry: AppEntry) -> AppDetailModel {
        AppDetailModel(
            appID: entry.appID, name: displayName(for: entry.appID), isDLC: isDLC(entry.appID),
            dlc: entry.dlc.map { .init(appID: $0, name: displayName(for: $0)) },
            install: isDLC(entry.appID) ? nil : library.state(for: entry.appID))
    }

    private func refreshDetail() {
        guard let id = detailAppID, let entry = entryByID[id] else { return }
        detail.apply(model(for: entry))
    }

    private func closeDetail() {
        guard inDetail else { return }
        detail.preview.cancel()
        detail.setFeedback(nil)
        detailAppID = nil
        updateVisibility()
        layoutSubtreeIfNeeded()
        let maxY = max(0, (pageScroll.documentView?.frame.height ?? 0) - pageScroll.contentView.bounds.height)
        pageScroll.contentView.scroll(to: NSPoint(x: 0, y: min(gridScrollY, maxY)))
        pageScroll.reflectScrolledClipView(pageScroll.contentView)
        if window != nil, !gridContainer.isHidden { window?.makeFirstResponder(gridContainer) }
    }

    // MARK: - Play and Install

    private func playOrInstall(_ appID: Int) {
        switch cardAction(for: appID) {
        case .play:    play(appID: appID)
        case .install: install(appID: appID)
        case .none:    NSSound.beep()
        }
    }

    private func playSelected() {
        guard selection.count == 1, let id = selection.first else { NSSound.beep(); return }
        playOrInstall(id)
    }

    /// Opens `steam://run/<id>`: Steam starts if it isn't running, then launches the
    /// game. Unlocked games only launch while macSteam+ is installed in Steam, so when
    /// it isn't, this asks first.
    func play(appID: Int) {
        guard !isChecking else { return }
        isChecking = true
        let name = displayName(for: appID)
        let status = steamStatus
        Task { [weak self] in
            let found = await Task.detached { status() }.value
            guard let self else { return }
            self.isChecking = false
            if found == .installed {
                self.launch(appID: appID, name: name)
                return
            }
            switch self.askNotActive(found, name) {
            case .openSetup:    self.onOpenSteamSetup?()
            case .launchAnyway: self.launch(appID: appID, name: name)
            case .cancel:       break
            }
        }
    }

    func install(appID: Int) {
        let name = displayName(for: appID)
        let running = SteamLauncher.isSteamRunning()
        if SteamLauncher.install(appID: appID) {
            flash(running ? "Opening the install for \(name)…" : "Starting Steam…")
        } else {
            flash("Couldn’t open Steam.")
        }
    }

    private func launch(appID: Int, name: String) {
        let running = SteamLauncher.isSteamRunning()
        if SteamLauncher.run(appID: appID) {
            flash(running ? "Launching \(name)…" : "Starting Steam…")
        } else {
            flash("Couldn’t open Steam.")
        }
    }

    // Brief feedback beside the count (and in the detail's Play row), also spoken.
    private func flash(_ text: String) {
        feedbackToken += 1
        let token = feedbackToken
        infoLabel.stringValue = text
        detail.setFeedback(text)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.feedbackToken == token else { return }
            self.detail.setFeedback(nil)
            self.updateInfo()
        }
    }

    static func makeNotActiveAlert(status: SteamInstaller.Status, gameName: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch status {
        case .steamMissing:
            alert.messageText = "Steam isn’t installed"
            alert.informativeText = "macSteam+ couldn’t find Steam in Applications. Install Steam, then "
                + "use Steam Setup to add macSteam+. Unlocked games only launch while macSteam+ is "
                + "installed in Steam."
        case .outdated:
            alert.messageText = "macSteam+ in Steam is out of date"
            alert.informativeText = "Unlocked games only launch while macSteam+ is installed in Steam, "
                + "and the copy in Steam needs an update. Open Steam Setup to update it, or launch "
                + "\(gameName) anyway."
        default:
            alert.messageText = "macSteam+ isn’t installed in Steam"
            alert.informativeText = "Unlocked games only launch while macSteam+ is installed in Steam. "
                + "Open Steam Setup to install it, or launch \(gameName) anyway."
        }
        alert.addButton(withTitle: "Open Steam Setup")   // .alertFirstButtonReturn
        alert.addButton(withTitle: "Launch Anyway")      // .alertSecondButtonReturn
        alert.addButton(withTitle: "Cancel")             // .alertThirdButtonReturn
        return alert
    }

    // MARK: - Remove

    // A base game takes its nested DLC with it; a DLC goes alone. The store owns the
    // change (removeApps drops each app's depot-key group).
    private func removeSelected() {
        let ids = visibleIDs.filter { selection.contains($0) }
        guard !ids.isEmpty else { NSSound.beep(); return }
        remove(ids)
    }

    private func remove(_ ids: [Int]) {
        var removed = Set<Int>()
        for id in ids {
            removed.insert(id)
            if let entry = entryByID[id] { removed.formUnion(entry.dlc) }
        }
        guard !removed.isEmpty else { NSSound.beep(); return }

        let removedList = appIDs.filter { removed.contains($0) }
        if let gate = confirmRemoval, !gate(removedList) { return }
        guard performRemoval?(removedList) ?? false else { return }

        setSelection(selection.subtracting(removed), anchor: nil)
        reloadEntries()
        if let id = detailAppID {
            if entryByID[id] == nil { closeDetail() } else { refreshDetail() }
        }
    }
}

// MARK: - Search

extension AppCardListView: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        query = searchField.stringValue
        rebuildGrid()
    }
}

// MARK: - Context menu

extension AppCardListView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let ids = visibleIDs.filter { selection.contains($0) }
        guard !ids.isEmpty else { return }

        if ids.count == 1, let id = ids.first {
            let name = displayName(for: id)
            switch cardAction(for: id) {
            case .play:
                menu.addItem(menuItem("Play \(name)", #selector(playMenuItem)))
            case .install:
                menu.addItem(menuItem("Install \(name)", #selector(installMenuItem)))
            case .none:
                break
            }
            menu.addItem(menuItem("Show Details", #selector(detailsMenuItem)))
            menu.addItem(.separator())
        }
        menu.addItem(menuItem(removeMenuTitle(for: ids), #selector(removeMenuItem)))
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func removeMenuTitle(for ids: [Int]) -> String {
        if ids.count == 1, let id = ids.first {
            let n = dlcCount(for: id)
            if n > 0 { return "Remove \(displayName(for: id)) and \(n) DLC" }
            return "Remove \(displayName(for: id))"
        }
        return "Remove \(ids.count) Items"
    }

    @objc private func playMenuItem() { playSelected() }
    @objc private func installMenuItem() { playSelected() }
    @objc private func detailsMenuItem() { openSelected() }
    @objc private func removeMenuItem() { removeSelected() }
}
