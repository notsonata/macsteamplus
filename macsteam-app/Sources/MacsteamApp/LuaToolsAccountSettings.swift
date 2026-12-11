// The "LuaTools Account" group in Settings: sign in with Discord or a /login code, or sign out.
import AppKit

@MainActor
final class LuaToolsAccountSection: NSStackView {
    private var card: SettingsCard?
    private var messageFootnote: NSView?
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString:
        "Your session is stored in the macOS Keychain and renewed automatically. "
        + "After an app update macOS may ask for Keychain access; choose Always Allow.")

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false

        let header = settingsGroupLabel("LuaTools Account")
        addArrangedSubview(header)

        messageLabel.font = Typography.caption
        messageLabel.textColor = Colors.secondaryText
        messageLabel.maximumNumberOfLines = 3
        messageLabel.isSelectable = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        noteLabel.font = Typography.caption
        noteLabel.textColor = Colors.quiet
        noteLabel.maximumNumberOfLines = 3
        noteLabel.isSelectable = false
        noteLabel.translatesAutoresizingMaskIntoConstraints = false

        rebuildCard()
        for label in [messageLabel, noteLabel] {
            let footnote = makeSettingsFootnote(label)
            addArrangedSubview(footnote)
            footnote.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        messageFootnote = messageLabel.superview
        messageFootnote?.isHidden = true

        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged),
                                               name: LuaToolsAuth.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(signInChanged),
                                               name: LuaToolsSignIn.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func accountChanged() { rebuildCard() }

    @objc private func signInChanged() {
        let signIn = LuaToolsSignIn.shared
        let message = signIn.state == .idle ? signIn.lastMessage : nil
        messageLabel.stringValue = message ?? ""
        messageFootnote?.isHidden = message == nil
        rebuildCard()
    }

    private func rebuildCard() {
        let auth = LuaToolsAuth.shared
        let signIn = LuaToolsSignIn.shared
        let rows: [SettingRow]
        if signIn.state != .idle {
            let title = signIn.state == .code ? "Signing in with your code…" : "Finish signing in in your browser…"
            let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelSignIn))
            cancel.bezelStyle = .rounded
            cancel.setAccessibilityLabel("Cancel sign-in")
            rows = [SettingRow(title: title,
                               subtitle: "Cancel to stop and try a different way of signing in.",
                               control: cancel)]
        } else if auth.isSignedIn {
            let name = auth.displayName ?? auth.email ?? "LuaTools account"
            let subtitle: String
            if auth.isBotProvisioned {
                subtitle = "Discord-bot placeholder account, created by /login."
            } else if let email = auth.email, email != name {
                subtitle = email
            } else {
                subtitle = "Discord"
            }
            let signOut = NSButton(title: "Sign Out", target: self, action: #selector(signOut))
            signOut.bezelStyle = .rounded
            signOut.setAccessibilityLabel("Sign out of LuaTools")
            rows = [SettingRow(title: name, subtitle: subtitle, control: signOut)]
        } else {
            let discord = NSButton(title: "Sign in with Discord", target: self,
                                   action: #selector(signInWithDiscord))
            discord.bezelStyle = .rounded
            let code = NSButton(title: "Use a /login code\u{2026}", target: self, action: #selector(useCode))
            code.bezelStyle = .rounded
            let buttons = NSStackView(views: [discord, code])
            buttons.orientation = .horizontal
            buttons.alignment = .centerY
            buttons.spacing = 10
            buttons.setAccessibilityLabel("Sign in to LuaTools")
            rows = [SettingRow(title: "Sign in to LuaTools",
                               subtitle: "Sign in with Discord in your browser, or run /login in the "
                                   + "LuaTools Discord and enter the code it gives you.",
                               control: buttons)]
        }

        let newCard = SettingsCard(rows: rows)
        if let card {
            removeArrangedSubview(card)
            card.removeFromSuperview()
        }
        insertArrangedSubview(newCard, at: 1)
        newCard.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        card = newCard
    }

    @objc private func signInWithDiscord() { LuaToolsSignIn.shared.startDiscord() }

    @objc private func cancelSignIn() { LuaToolsSignIn.shared.cancel() }

    @objc private func signOut() {
        LuaToolsAuth.shared.signOut()
        messageLabel.stringValue = ""
        messageFootnote?.isHidden = true
    }

    // A small prompt for the code. Return in it presses Sign In, nothing else.
    @objc private func useCode() {
        let alert = NSAlert()
        alert.messageText = "Sign in with a /login code"
        alert.informativeText = "Run /login in the LuaTools Discord, then enter the 6-character code it gives you."
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Code from /login"
        field.setAccessibilityLabel("Login code from the LuaTools Discord bot")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        LuaToolsSignIn.shared.start(code: field.stringValue)
    }
}
