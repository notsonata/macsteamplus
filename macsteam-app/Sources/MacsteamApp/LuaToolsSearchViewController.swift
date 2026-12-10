import AppKit

final class LuaToolsSearchViewController: NSViewController {
    var onDownload: (URL) -> Void

    private let query = NSSearchField()
    private let results = NSPopUpButton()
    private let sources = NSPopUpButton()
    private let token = NSSecureTextField()
    private let status = NSTextField(labelWithString: "Search for a game or enter its app ID.")
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private let fetchButton = NSButton(title: "Fetch Direct", target: nil, action: nil)
    private let apiButton = NSButton(title: "Fetch via LuaTools API (Recommended)", target: nil, action: nil)
    private var games: [LuaToolsGame] = []
    private var availableSources: [String] = []
    private var busy = false
    // The running search, source check or fetch. Cancel stops it so a late
    // result can't import after the sheet is gone.
    private var task: Task<Void, Never>?

    init(onDownload: @escaping (URL) -> Void) {
        self.onDownload = onDownload
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 305))
        query.placeholderString = "Game name or Steam app ID"
        query.target = self
        query.action = #selector(searchAction)
        searchButton.target = self
        searchButton.action = #selector(searchAction)
        fetchButton.target = self
        fetchButton.action = #selector(fetchAction)
        apiButton.target = self
        apiButton.action = #selector(fetchViaAPIAction)
        results.target = self
        results.action = #selector(gameChanged)
        sources.target = self
        sources.action = #selector(sourceChanged)
        token.placeholderString = "LuaTools access token (API option only)"
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.textColor = .secondaryLabelColor

        let searchRow = NSStackView(views: [query, searchButton])
        searchRow.spacing = 8
        let accountHelp = NSTextField(labelWithString: "For the LuaTools API, connect your Discord account at lua.tools, then paste your access token.")
        accountHelp.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        accountHelp.textColor = .secondaryLabelColor
        accountHelp.lineBreakMode = .byWordWrapping
        accountHelp.maximumNumberOfLines = 2
        let openLuaTools = NSButton(title: "Open lua.tools", target: self, action: #selector(openLuaToolsAction))
        let close = NSButton(title: "Cancel", target: self, action: #selector(closeAction))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [spacer, close, fetchButton, apiButton])
        actions.spacing = 8
        let stack = NSStackView(views: [searchRow, results, sources, token, accountHelp, openLuaTools, status, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        for child in [searchRow, results, sources, token, accountHelp, status, actions] {
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            query.widthAnchor.constraint(greaterThanOrEqualToConstant: 250),
        ])
        results.isEnabled = false
        sources.isEnabled = false
        fetchButton.isEnabled = false
        apiButton.isEnabled = false
        view = root
    }

    @objc private func searchAction() {
        let term = query.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !busy else { return }
        games = []
        results.removeAllItems()
        sources.removeAllItems()
        availableSources = []
        setBusy(true, message: "Searching…")
        task = Task {
            do {
                let found: [LuaToolsGame]
                if let id = Int(term), id > 0 {
                    found = [LuaToolsGame(id: id, name: term)]
                } else {
                    found = try await LuaToolsClient.search(term)
                }
                guard !Task.isCancelled else { return }
                games = found
                results.addItems(withTitles: found.map { "\($0.name) (\($0.id))" })
                setBusy(false, message: found.isEmpty ? "No games found." : "Checking free sources…")
                if !found.isEmpty { checkSources() }
            } catch {
                guard !Task.isCancelled else { return }
                setBusy(false, message: error.localizedDescription)
            }
        }
    }

    @objc private func gameChanged() { checkSources() }

    private func checkSources() {
        guard games.indices.contains(results.indexOfSelectedItem), !busy else { return }
        let game = games[results.indexOfSelectedItem]
        availableSources = []
        sources.removeAllItems()
        setBusy(true, message: "Checking free sources…")
        task = Task {
            do {
                let found = try await LuaToolsClient.sources(for: game.id)
                guard !Task.isCancelled else { return }
                availableSources = found
                sources.addItems(withTitles: availableSources)
                setBusy(false, message: availableSources.isEmpty
                    ? "No free ZIP source is available for this game."
                    : "Choose a source and fetch its ZIP.")
            } catch {
                guard !Task.isCancelled else { return }
                // The availability service can fail independently of the public downloads.
                availableSources = LuaToolsSource.allCases.map(\.rawValue)
                sources.addItems(withTitles: availableSources)
                setBusy(false, message: "Availability check failed. You can still try a source.")
            }
        }
    }

    @objc private func fetchAction() {
        guard games.indices.contains(results.indexOfSelectedItem),
              availableSources.indices.contains(sources.indexOfSelectedItem), !busy else { return }
        let game = games[results.indexOfSelectedItem]
        guard let source = LuaToolsClient.directSource(named: availableSources[sources.indexOfSelectedItem]) else {
            status.stringValue = "This source is available through the LuaTools API only."
            return
        }
        let appID = game.id
        fetch("Fetching \(game.name) from \(source.rawValue)…") {
            try await LuaToolsClient.downloadDirect(appID: appID, source: source)
        }
    }

    @objc private func fetchViaAPIAction() {
        guard games.indices.contains(results.indexOfSelectedItem),
              availableSources.indices.contains(sources.indexOfSelectedItem), !busy else { return }
        let bearer = token.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bearer.isEmpty else {
            status.stringValue = "Connect Discord to LuaTools and paste your access token to use its API."
            return
        }
        let game = games[results.indexOfSelectedItem]
        let source = availableSources[sources.indexOfSelectedItem]
        fetch("Fetching \(game.name) via LuaTools API…") {
            try await LuaToolsClient.downloadViaAPI(appID: game.id, name: game.name,
                                                   source: source, token: bearer)
        }
    }

    private func fetch(_ message: String, _ download: @escaping @Sendable () async throws -> URL) {
        setBusy(true, message: message)
        task = Task {
            do {
                let file = try await download()
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: file)
                    return
                }
                dismiss(self)
                onDownload(file)
            } catch {
                guard !Task.isCancelled else { return }
                setBusy(false, message: error.localizedDescription)
            }
        }
    }

    @objc private func sourceChanged() {
        fetchButton.isEnabled = !busy && selectedDirectSource() != nil
    }

    private func selectedDirectSource() -> LuaToolsSource? {
        guard availableSources.indices.contains(sources.indexOfSelectedItem) else { return nil }
        return LuaToolsClient.directSource(named: availableSources[sources.indexOfSelectedItem])
    }

    @objc private func openLuaToolsAction() {
        NSWorkspace.shared.open(URL(string: "https://lua.tools/")!)
    }

    @objc private func closeAction() {
        task?.cancel()
        dismiss(self)
    }

    private func setBusy(_ value: Bool, message: String) {
        busy = value
        status.stringValue = message
        searchButton.isEnabled = !value
        results.isEnabled = !value && !games.isEmpty
        sources.isEnabled = !value && !availableSources.isEmpty
        fetchButton.isEnabled = !value && selectedDirectSource() != nil
        apiButton.isEnabled = !value && !availableSources.isEmpty
    }
}
