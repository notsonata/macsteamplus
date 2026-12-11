// Source check and fetch controls for one selected game, shared by the
// Import search panel and the Trending page.
import AppKit

/// State shared by every fetch control: whether the importer is reading or applying files.
@MainActor
final class LuaToolsSession {
    static let shared = LuaToolsSession()
    static let didChange = Notification.Name("LuaToolsSessionDidChange")

    var importerBusy = false {
        didSet { if importerBusy != oldValue { post() } }
    }

    private init() {}

    private func post() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

// A text field that reports focus, so a page can drop a Return shortcut
// while the user is typing in it.
final class FocusAwareTextField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }
}

@MainActor
final class LuaToolsFetchView: NSView {
    /// A fetched ZIP, ready for the importer. The receiver owns the file.
    var onDownload: ((URL) -> Void)?
    /// True from the start of a download until it finishes, fails or is cancelled.
    var onFetchingChanged: ((Bool) -> Void)?
    /// True while the /login code field has focus.
    var onEditingChanged: ((Bool) -> Void)?

    private enum Phase { case idle, checking, fetching }

    private let sources = NSPopUpButton()
    private var fetchButton: NSButton!
    private var apiButton: NSButton!
    // LuaTools account row: sign in, waiting for the browser, or signed in.
    private var discordButton: NSButton!
    private var codeToggleButton: NSButton!
    private var codeSubmitButton: NSButton!
    private var signOutButton: NSButton!
    private var waitingCancelButton: NSButton!
    private let codeField = FocusAwareTextField()
    private let signedInLabel = NSTextField(labelWithString: "")
    private let waitingLabel = NSTextField(labelWithString: "")
    private let botHint = NSTextField(wrappingLabelWithString: "")
    private let waitingSpinner = NSProgressIndicator()
    private var signedOutRow: NSStackView!
    private var waitingRow: NSStackView!
    private var signedInRow: NSStackView!
    private var codeRow: NSStackView!
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private var cancelButton: NSButton!
    private var statusRow: NSStackView!

    private(set) var game: LuaToolsGame?
    private var availableSources: [String] = []
    private var phase: Phase = .idle
    private var codeExpanded = false
    private var codeFieldFocused = false
    // The API button was pressed while signed out; the sign-in row is highlighted until then.
    private var signInRequested = false
    private static let signInPrompt = "Sign in to LuaTools to use its API."
    private var showingSignInPrompt = false
    // The running source check or fetch. A newer one, clear() or
    // cancelInFlight() cancels it so a late result can't touch the UI or import.
    private var task: Task<Void, Never>?

    /// The selected game is already in the library: fetching again is allowed (it updates
    /// the keys), so the buttons read "Fetch Again" and lose their accent highlight.
    var isAlreadyInLibrary = false {
        didSet {
            guard isAlreadyInLibrary != oldValue else { return }
            fetchButton.title = isAlreadyInLibrary ? "Fetch Again" : "Fetch"
            apiButton.title = isAlreadyInLibrary ? "Fetch Again via LuaTools API" : "Fetch via LuaTools API"
            updateControls()
        }
    }

    var isFetching: Bool { phase == .fetching }
    var isChecking: Bool { phase == .checking }
    /// The message in the status row, e.g. "Downloaded … from Ryuu."
    var statusText: String { statusLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged),
                                               name: LuaToolsSession.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged),
                                               name: LuaToolsAuth.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(signInChanged),
                                               name: LuaToolsSignIn.didChange, object: nil)
        updateControls()
        refreshAccount()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        sources.translatesAutoresizingMaskIntoConstraints = false
        sources.target = self
        sources.action = #selector(sourceChanged)
        sources.setAccessibilityLabel("Source")
        sources.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        fetchButton = makeButton(title: "Fetch", target: self, action: #selector(fetchAction))
        apiButton = makeButton(title: "Fetch via LuaTools API", target: self,
                               action: #selector(fetchViaAPIAction))

        let sourceLabel = NSTextField(labelWithString: "Source")
        sourceLabel.font = Typography.body
        sourceLabel.textColor = Colors.secondaryText
        let sourceRow = NSStackView(views: [sourceLabel, sources, fetchButton, apiButton])
        sourceRow.orientation = .horizontal
        sourceRow.alignment = .centerY
        sourceRow.spacing = 8
        sourceRow.setCustomSpacing(6, after: sourceLabel)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel("Working")

        statusLabel.font = Typography.caption
        statusLabel.textColor = Colors.secondaryText
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        cancelButton = makeButton(title: "Cancel", target: self, action: #selector(cancelFetchAction))
        cancelButton.controlSize = .small
        cancelButton.isHidden = true
        cancelButton.setAccessibilityLabel("Cancel fetch")

        statusRow = NSStackView(views: [spinner, statusLabel, cancelButton])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.isHidden = true

        // The API option needs a LuaTools account: sign in here, or see Settings.
        let promptLabel = NSTextField(labelWithString: "Sign in to use the LuaTools API")
        promptLabel.font = Typography.caption
        promptLabel.textColor = Colors.secondaryText
        promptLabel.lineBreakMode = .byTruncatingTail
        promptLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        discordButton = makeButton(title: "Sign in with Discord", target: self,
                                   action: #selector(signInWithDiscordAction))
        codeToggleButton = makeButton(title: "Use a /login code…", target: self,
                                      action: #selector(toggleCodeAction))
        for button in [discordButton!, codeToggleButton!] { button.controlSize = .small }
        discordButton.setAccessibilityLabel("Sign in with Discord")
        codeToggleButton.setAccessibilityLabel("Use a login code from the LuaTools Discord")
        signedOutRow = NSStackView(views: [promptLabel, discordButton, codeToggleButton])
        signedOutRow.orientation = .horizontal
        signedOutRow.alignment = .centerY
        signedOutRow.spacing = 8

        codeField.translatesAutoresizingMaskIntoConstraints = false
        codeField.controlSize = .small
        codeField.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        codeField.placeholderString = "Code from /login"
        codeField.setAccessibilityLabel("Login code from the LuaTools Discord bot")
        codeField.delegate = self
        codeField.onFocusChange = { [weak self] focused in
            self?.codeFieldFocused = focused
            self?.onEditingChanged?(focused)
        }
        codeField.widthAnchor.constraint(equalToConstant: 150).isActive = true
        codeSubmitButton = makeButton(title: "Sign In", target: self, action: #selector(submitCodeAction))
        codeSubmitButton.controlSize = .small
        codeRow = NSStackView(views: [codeField, codeSubmitButton])
        codeRow.orientation = .horizontal
        codeRow.alignment = .centerY
        codeRow.spacing = 8
        codeRow.isHidden = true

        waitingSpinner.style = .spinning
        waitingSpinner.controlSize = .small
        waitingSpinner.isDisplayedWhenStopped = false
        waitingSpinner.translatesAutoresizingMaskIntoConstraints = false
        waitingSpinner.setAccessibilityLabel("Signing in")
        waitingLabel.font = Typography.caption
        waitingLabel.textColor = Colors.secondaryText
        waitingLabel.lineBreakMode = .byTruncatingTail
        waitingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        waitingCancelButton = makeButton(title: "Cancel", target: self, action: #selector(cancelSignInAction))
        waitingCancelButton.controlSize = .small
        waitingCancelButton.setAccessibilityLabel("Cancel sign-in")
        waitingRow = NSStackView(views: [waitingSpinner, waitingLabel, waitingCancelButton])
        waitingRow.orientation = .horizontal
        waitingRow.alignment = .centerY
        waitingRow.spacing = 8
        waitingRow.isHidden = true

        signedInLabel.font = Typography.caption
        signedInLabel.textColor = Colors.secondaryText
        signedInLabel.lineBreakMode = .byTruncatingTail
        signedInLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        signOutButton = makeButton(title: "Sign Out", target: self, action: #selector(signOutAction))
        signOutButton.controlSize = .small
        signedInRow = NSStackView(views: [signedInLabel, signOutButton])
        signedInRow.orientation = .horizontal
        signedInRow.alignment = .centerY
        signedInRow.spacing = 8
        signedInRow.isHidden = true

        botHint.stringValue = "This is a Discord-bot placeholder account, created by the /login command."
        botHint.font = Typography.caption
        botHint.textColor = Colors.quiet
        botHint.maximumNumberOfLines = 2
        botHint.isSelectable = false
        botHint.isHidden = true

        let account = NSStackView(views: [signedOutRow, codeRow, waitingRow, signedInRow, botHint])
        account.orientation = .vertical
        account.alignment = .leading
        account.spacing = 6

        let stack = NSStackView(views: [sourceRow, statusRow, account])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            sourceRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            account.widthAnchor.constraint(equalTo: stack.widthAnchor),
            signedOutRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            waitingRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            signedInRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            botHint.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    // MARK: - Selection

    /// Shows the controls for `game` and checks which free sources have it.
    /// Cancels a running check. Ignored while a fetch runs.
    func select(_ game: LuaToolsGame) {
        guard phase != .fetching else { return }
        task?.cancel()
        self.game = game
        availableSources = []
        sources.removeAllItems()
        setPhase(.checking)
        setStatus("Checking free sources…")
        let appID = game.id
        task = Task { [weak self] in
            do {
                let found = try await LuaToolsClient.sources(for: appID)
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.availableSources = found
                self.sources.addItems(withTitles: found)
                self.selectFirstDirectSource()
                self.setPhase(.idle)
                self.setStatus(found.isEmpty
                    // The LuaTools API serves the same sources, so it can't fetch this either.
                    ? "No source has this game yet, including through the LuaTools API. Check back later."
                    : self.selectedDirectSource() == nil
                    ? "This game is available through the LuaTools API only."
                    : "Choose a source and fetch its ZIP.")
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                // The availability service can fail independently of the public downloads.
                let all = LuaToolsSource.allCases.map(\.rawValue)
                self.availableSources = all
                self.sources.addItems(withTitles: all)
                self.selectFirstDirectSource()
                self.setPhase(.idle)
                self.setStatus("Availability check failed. You can still try a source.")
            }
        }
    }

    /// Forgets the game and stops a running check or fetch. A fetch that still
    /// completes deletes its own file.
    func clear() {
        task?.cancel()
        task = nil
        game = nil
        availableSources = []
        sources.removeAllItems()
        setPhase(.idle)
        setStatus("")
    }

    /// Stops a running check or fetch (the page was left, or Cancel was pressed).
    /// After a cancelled check the sources are unknown, so the game is forgotten.
    func cancelInFlight() {
        switch phase {
        case .idle:
            return
        case .fetching:
            task?.cancel()
            task = nil
            setPhase(.idle)
            setStatus("Fetch cancelled.")
        case .checking:
            clear()
        }
    }

    // The list is alphabetical, so an API-only source can come first. Start on
    // one that Fetch can use.
    private func selectFirstDirectSource() {
        if let index = availableSources.firstIndex(where: { LuaToolsClient.directSource(named: $0) != nil }) {
            sources.selectItem(at: index)
        }
    }

    @objc private func sourceChanged() {
        updateControls()
        if !availableSources.isEmpty, selectedDirectSource() == nil {
            setStatus("This source is available through the LuaTools API only.")
        } else if phase == .idle, !availableSources.isEmpty {
            setStatus("Choose a source and fetch its ZIP.")
        }
    }

    private func selectedDirectSource() -> LuaToolsSource? {
        guard availableSources.indices.contains(sources.indexOfSelectedItem) else { return nil }
        return LuaToolsClient.directSource(named: availableSources[sources.indexOfSelectedItem])
    }

    // MARK: - Fetch

    @objc private func fetchAction() {
        guard phase == .idle, !LuaToolsSession.shared.importerBusy, let game else { return }
        guard let source = selectedDirectSource() else {
            setStatus("This source is available through the LuaTools API only.")
            return
        }
        let appID = game.id
        let name = displayName(game)
        fetch("Fetching \(name) from \(source.rawValue)…",
              done: "Downloaded \(name) from \(source.rawValue).") {
            try await LuaToolsClient.downloadDirect(appID: appID, source: source)
        }
    }

    @objc private func fetchViaAPIAction() {
        guard phase == .idle, !LuaToolsSession.shared.importerBusy, let game,
              availableSources.indices.contains(sources.indexOfSelectedItem) else { return }
        guard LuaToolsAuth.shared.isSignedIn else {
            requestSignIn()
            return
        }
        let source = availableSources[sources.indexOfSelectedItem]
        let name = displayName(game)
        fetch("Fetching \(name) via LuaTools API…",
              done: "Downloaded \(name) via LuaTools API.") {
            // Refreshes a short-lived session first; the token never leaves this call.
            let token = try await LuaToolsAuth.shared.validAccessToken()
            return try await LuaToolsClient.downloadViaAPI(appID: game.id, name: game.name,
                                                           source: source, token: token)
        }
    }

    private func displayName(_ game: LuaToolsGame) -> String {
        game.name == String(game.id) ? "app \(game.id)" : game.name
    }

    private func fetch(_ message: String, done: String,
                       _ download: @escaping @Sendable () async throws -> URL) {
        task?.cancel()
        setPhase(.fetching)
        setStatus(message)
        task = Task { [weak self] in
            do {
                let file = try await download()
                // Cancelled while downloading (new action or page left): drop the file.
                guard let self, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: file)
                    return
                }
                self.task = nil
                self.setPhase(.idle)
                self.setStatus(done)
                if let onDownload = self.onDownload {
                    onDownload(file)
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.setPhase(.idle)
                // A refresh the server rejected signs the account out; show the sign-in row again.
                self.refreshAccount()
                self.setStatus(error.localizedDescription)
            }
        }
    }

    @objc private func cancelFetchAction() { cancelInFlight() }

    // MARK: - LuaTools account

    @objc private func signInWithDiscordAction() {
        signInRequested = false
        LuaToolsSignIn.shared.startDiscord()
    }

    @objc private func toggleCodeAction() {
        setCodeExpanded(!codeExpanded)
        if codeExpanded { window?.makeFirstResponder(codeField) }
    }

    @objc private func submitCodeAction() {
        let code = codeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        signInRequested = false
        codeField.stringValue = ""
        LuaToolsSignIn.shared.start(code: code)
    }

    @objc private func cancelSignInAction() { LuaToolsSignIn.shared.cancel() }

    @objc private func signOutAction() {
        LuaToolsAuth.shared.signOut()
        setStatus("Signed out of LuaTools.")
    }

    // "Fetch via LuaTools API" while signed out: say so and point at the sign-in row.
    // The browser flow is never started for the user.
    private func requestSignIn() {
        if LuaToolsSignIn.shared.isBusy {
            setStatus("Finish signing in to LuaTools first.")
            return
        }
        signInRequested = true
        refreshAccount()
        setStatus(Self.signInPrompt)
        signedOutRow.wantsLayer = true
        signedOutRow.layer?.removeAllAnimations()
        let flash = CABasicAnimation(keyPath: "opacity")
        flash.fromValue = 0.25
        flash.toValue = 1
        flash.duration = 0.6
        signedOutRow.layer?.add(flash, forKey: "attention")
    }

    private func setCodeExpanded(_ expanded: Bool) {
        codeExpanded = expanded
        refreshAccount()
    }

    // If the code field goes away while it has focus, end editing so the page gets its
    // Return shortcut back (a hidden field never reports losing focus).
    private func endCodeEditingIfNeeded() {
        guard codeFieldFocused else { return }
        if let window, window.firstResponder === codeField || codeField.currentEditor() != nil {
            window.makeFirstResponder(nil)
        }
        codeFieldFocused = false
        onEditingChanged?(false)
    }

    @objc private func sessionChanged() { updateControls() }

    @objc private func accountChanged() { refreshAccount() }

    @objc private func signInChanged() {
        refreshAccount()
        let signIn = LuaToolsSignIn.shared
        // The "sign in" prompt is stale once a sign-in is running.
        if signIn.isBusy, showingSignInPrompt { setStatus("") }
        guard signIn.state == .idle, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        if let message = signIn.lastMessage {
            setStatus(message)
            if codeExpanded, !signedOutRow.isHidden { window?.makeFirstResponder(codeField) }
        } else if LuaToolsAuth.shared.isSignedIn {
            setStatus("Signed in to LuaTools.")
        }
    }

    private func refreshAccount() {
        let auth = LuaToolsAuth.shared
        let signIn = LuaToolsSignIn.shared
        let waiting = signIn.state != .idle
        let signedIn = !waiting && auth.isSignedIn
        let signedOut = !waiting && !signedIn
        if !signedOut { signInRequested = false }

        signedOutRow.isHidden = !signedOut
        codeRow.isHidden = !(signedOut && codeExpanded)
        waitingRow.isHidden = !waiting
        signedInRow.isHidden = !signedIn
        botHint.isHidden = !(signedIn && auth.isBotProvisioned)
        if waiting { waitingSpinner.startAnimation(nil) } else { waitingSpinner.stopAnimation(nil) }
        waitingLabel.stringValue = signIn.state == .code
            ? "Signing in with your code…" : "Finish signing in in your browser…"
        signedInLabel.stringValue = "Signed in as \(auth.displayName ?? auth.email ?? "your LuaTools account")"
        setPrimary(discordButton, signInRequested)
        if !(signedOut && codeExpanded) { endCodeEditingIfNeeded() }
    }

    // MARK: - State

    private func setPhase(_ newPhase: Phase) {
        let wasFetching = phase == .fetching
        phase = newPhase
        updateControls()
        if wasFetching != (newPhase == .fetching) {
            onFetchingChanged?(newPhase == .fetching)
        }
    }

    private func updateControls() {
        let idle = phase == .idle
        let busy = LuaToolsSession.shared.importerBusy
        // Hidden outright (not just undrawn) so the status row's stack closes up.
        spinner.isHidden = idle
        if idle { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        cancelButton.isHidden = phase != .fetching
        sources.isEnabled = idle && !availableSources.isEmpty
        let direct = selectedDirectSource() != nil
        fetchButton.isEnabled = idle && !busy && direct
        apiButton.isEnabled = idle && !busy && !availableSources.isEmpty

        // Once the check is done, the action that applies is the primary one:
        // Fetch for a direct source, the API button for an API-only source.
        // No Return shortcut: Return belongs to the search field and Import.
        let ready = idle && !busy && game != nil && !availableSources.isEmpty
        setPrimary(fetchButton, ready && direct && !isAlreadyInLibrary)
        setPrimary(apiButton, ready && !direct && !isAlreadyInLibrary)
    }

    private func setPrimary(_ button: NSButton, _ primary: Bool) {
        button.bezelColor = primary ? .controlAccentColor : nil
        if #available(macOS 26.0, *) {
            // Liquid Glass: a tinted, prominent bezel.
            button.tintProminence = primary ? .primary : .automatic
        }
        button.setAccessibilityHelp(primary ? "Suggested action" : nil)
    }

    // Shown and announced; an empty message hides the row.
    private func setStatus(_ text: String) {
        showingSignInPrompt = text == Self.signInPrompt
        statusLabel.stringValue = text
        statusRow.isHidden = text.isEmpty && phase == .idle
        guard !text.isEmpty else { return }
        NSAccessibility.post(
            element: statusLabel as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - Login code field

extension LuaToolsFetchView: NSTextFieldDelegate {
    // Return in the code field signs in with it, never the page's default button. The page
    // drops its Return shortcut while the field has focus (onEditingChanged).
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard control === codeField, commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        submitCodeAction()
        return true
    }
}
