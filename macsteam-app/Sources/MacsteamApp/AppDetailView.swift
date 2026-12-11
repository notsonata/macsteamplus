// The Apps page detail, shown in place of the grid like Trending's: Back, the store
// preview, Play or Install, the unlocked DLC and the ways to remove the game.
import AppKit

struct AppDetailModel {
    struct DLC {
        let appID: Int
        let name: String
    }

    let appID: Int
    let name: String
    /// A DLC listed on its own: it has no Play button and nothing nested under it.
    let isDLC: Bool
    let dlc: [DLC]
    /// nil until the library has been scanned.
    let install: SteamInstallState?
}

/// The accent-filled Play / Install button. It is deliberately not the window's
/// default button, so Return can't launch a game by accident.
@MainActor
/// The detail page's Play or Install button: a native large button with a
/// leading symbol. Accent-tinted glass on macOS 26 and later, the accent push
/// button before. Not the default button, so Return can't launch a game.
private final class ProminentButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        controlSize = .large
        imagePosition = .imageLeading
        imageHugsTitle = true
        if #available(macOS 26.0, *) {
            bezelStyle = .glass
            tintProminence = .primary
        } else {
            bezelStyle = .push
            bezelColor = .controlAccentColor
        }
        widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func setLabel(_ text: String) {
        title = text
        let symbol = text == "Install" ? "arrow.down" : "play.fill"
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        setAccessibilityTitle(text)
    }
}

@MainActor
final class AppDetailView: NSStackView {
    var onBack: (() -> Void)?
    var onPlay: ((Int) -> Void)?
    var onInstall: ((Int) -> Void)?
    /// Asks the page to remove these app IDs (it adds a game's DLC and confirms).
    var onRemove: (([Int]) -> Void)?

    let preview = GamePreviewView()
    private(set) var backButton: NSButton!

    private let playHost = NSView()
    private let removeHost = NSView()
    private let dlcHost = NSView()
    private let playTitle = NSTextField(labelWithString: "")
    private let playSubtitle = NSTextField(labelWithString: "")
    private var playButton: ProminentButton!
    private var feedbackText: String?

    private var model: AppDetailModel?
    private var shownDLC = AppDetailView.dlcPageSize
    private static let dlcPageSize = 40

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        translatesAutoresizingMaskIntoConstraints = false

        backButton = makeButton(title: "Back to Apps", target: self, action: #selector(backPressed))
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        backButton.imagePosition = .imageLeading
        backButton.setAccessibilityLabel("Back to the apps list")
        let backRow = NSStackView(views: [backButton])
        backRow.orientation = .horizontal

        for host in [playHost, dlcHost, removeHost] {
            host.translatesAutoresizingMaskIntoConstraints = false
        }

        // Play sits right under Back, above the long preview, so launching never needs a scroll.
        for view in [backRow, playHost, preview, dlcHost, removeHost] { addArrangedSubview(view) }
        setCustomSpacing(20, after: playHost)
        setCustomSpacing(20, after: preview)
        setCustomSpacing(20, after: dlcHost)
        for view in [preview, playHost, dlcHost, removeHost] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        buildPlayRow()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Play row

    private func buildPlayRow() {
        playTitle.font = Typography.body
        playTitle.textColor = .labelColor
        playTitle.lineBreakMode = .byTruncatingTail
        playSubtitle.font = Typography.caption
        playSubtitle.textColor = Colors.secondaryText
        playSubtitle.lineBreakMode = .byTruncatingTail
        for label in [playTitle, playSubtitle] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        playButton = ProminentButton()
        playButton.target = self
        playButton.action = #selector(playPressed)
        playButton.setLabel("Play")
        playButton.setContentHuggingPriority(.required, for: .horizontal)
        playButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let text = NSStackView(views: [playTitle, playSubtitle])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [text, spacer, playButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false
        row.edgeInsets = NSEdgeInsets(top: SettingsCard.vInset + 2, left: SettingsCard.hInset,
                                      bottom: SettingsCard.vInset + 2, right: SettingsCard.hInset)

        let card = SoftCardView()
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        pin(makeSettingsGroup(caption: "Play", card: card), in: playHost)
    }

    // MARK: - Showing a game

    /// Loads the store preview and builds the sections for `model`.
    func show(_ model: AppDetailModel) {
        shownDLC = Self.dlcPageSize
        feedbackText = nil
        preview.load(appID: model.appID, fallbackName: model.name)
        apply(model)
    }

    /// Rebuilds the sections around the preview, for example after the install
    /// state, a name or the DLC list changes.
    func apply(_ model: AppDetailModel) {
        self.model = model
        backButton.setAccessibilityLabel("Back to the apps list")
        playHost.isHidden = model.isDLC
        updatePlayRow()
        buildDLCSection()
        buildRemoveSection()
    }

    func setFeedback(_ text: String?) {
        feedbackText = text
        updatePlayRow()
    }

    private func updatePlayRow() {
        guard let model, !model.isDLC else { return }
        let install = model.install
        let action = AppCardAction.action(isDLC: false, state: install)
        playTitle.stringValue = install?.label ?? "Play"
        if let feedbackText {
            playSubtitle.stringValue = feedbackText
        } else {
            switch install {
            case .installed, .none:
                playSubtitle.stringValue = "Starts Steam if it isn’t running, then launches the game."
            case .updatePending:
                playSubtitle.stringValue = "Steam will update it first; you can still play meanwhile."
            case .libraryOffline:
                playSubtitle.stringValue = "Connect the drive that holds the game, then play."
            case .incomplete, .notInstalled:
                playSubtitle.stringValue = "Opens Steam’s install dialog for this game."
            }
        }
        playButton.setLabel(action == .install ? "Install" : "Play")
        playButton.setAccessibilityLabel((action == .install ? "Install " : "Play ") + model.name)
    }

    // MARK: - DLC

    private func buildDLCSection() {
        dlcHost.subviews.forEach { $0.removeFromSuperview() }
        guard let model, !model.dlc.isEmpty else {
            dlcHost.isHidden = true
            return
        }
        dlcHost.isHidden = false

        var rows: [NSView] = []
        for dlc in model.dlc.prefix(shownDLC) {
            let remove = makeButton(title: "Remove…", target: self, action: #selector(removeDLCPressed(_:)))
            remove.tag = dlc.appID
            remove.hasDestructiveAction = true
            remove.setAccessibilityLabel("Remove \(dlc.name) from macSteam+")
            rows.append(SettingRow(title: dlc.name, subtitle: "App \(dlc.appID)", control: remove))
        }
        if model.dlc.count > shownDLC {
            rows.append(makeShowMoreRow(remaining: model.dlc.count - shownDLC))
        }
        let caption = model.dlc.count == 1 ? "Unlocked DLC (1)" : "Unlocked DLC (\(model.dlc.count))"
        pin(makeSettingsGroup(caption: caption, card: SettingsCard(rows: rows)), in: dlcHost)
    }

    private func makeShowMoreRow(remaining: Int) -> NSView {
        let button = makeButton(title: "Show \(min(remaining, Self.dlcPageSize)) More",
                                target: self, action: #selector(showMorePressed))
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            button.topAnchor.constraint(equalTo: row.topAnchor, constant: SettingsCard.vInset),
            button.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -SettingsCard.vInset),
        ])
        return row
    }

    // MARK: - Remove

    private func buildRemoveSection() {
        removeHost.subviews.forEach { $0.removeFromSuperview() }
        guard let model else { return }

        var rows: [NSView] = []
        if !model.isDLC, !model.dlc.isEmpty {
            let button = makeButton(title: "Remove DLC…", target: self, action: #selector(removeAllDLCPressed))
            button.hasDestructiveAction = true
            button.setAccessibilityLabel("Remove all \(model.dlc.count) DLC of \(model.name) from macSteam+")
            rows.append(SettingRow(
                title: "Remove all DLC",
                subtitle: "Keeps \(model.name) and removes its \(model.dlc.count) unlocked DLC.",
                control: button))
        }

        let title: String
        let subtitle: String
        if model.isDLC {
            title = "Remove this DLC"
            subtitle = "macSteam+ will no longer unlock it."
        } else if model.dlc.isEmpty {
            title = "Remove game"
            subtitle = "macSteam+ will no longer unlock the game."
        } else {
            title = "Remove game and \(model.dlc.count) DLC"
            subtitle = "Removes the game together with its DLC."
        }
        let gameButton = makeButton(title: "Remove…", target: self, action: #selector(removeGamePressed))
        gameButton.hasDestructiveAction = true
        gameButton.setAccessibilityLabel("\(title): \(model.name)")
        rows.append(SettingRow(title: title, subtitle: subtitle, control: gameButton))

        pin(makeSettingsGroup(caption: "Remove from macSteam+", card: SettingsCard(rows: rows)),
            in: removeHost)
    }

    // MARK: - Actions

    @objc private func backPressed() { onBack?() }

    @objc private func playPressed() {
        guard let model else { return }
        if AppCardAction.action(isDLC: model.isDLC, state: model.install) == .install {
            onInstall?(model.appID)
        } else {
            onPlay?(model.appID)
        }
    }

    @objc private func removeDLCPressed(_ sender: NSButton) { onRemove?([sender.tag]) }

    @objc private func removeAllDLCPressed() {
        guard let model else { return }
        onRemove?(model.dlc.map(\.appID))
    }

    @objc private func removeGamePressed() {
        guard let model else { return }
        onRemove?([model.appID])
    }

    @objc private func showMorePressed() {
        shownDLC += Self.dlcPageSize
        buildDLCSection()
    }

    private func pin(_ content: NSView, in host: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}
