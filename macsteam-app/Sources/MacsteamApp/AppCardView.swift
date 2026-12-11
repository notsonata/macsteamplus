// One game on the Apps page: the shared capsule card plus a soft selection tint
// and a Play or Install button that appears on hover and while selected.
import AppKit

/// What the card's round button does.
enum AppCardAction: Equatable {
    case play, install, none

    /// DLC can't be launched; everything else plays unless it is known not to be installed.
    static func action(isDLC: Bool, state: SteamInstallState?) -> AppCardAction {
        if isDLC { return .none }
        guard let state else { return .play }   // not scanned yet; Steam sorts it out
        return state.isPlayable ? .play : .install
    }
}

/// The small round Play or Install button over the card art. On macOS 26 and later
/// it is a disc of Liquid Glass tinted strongly toward the accent colour (Play) or at half strength toward black
/// (Install), with a white glyph; before that, a circular bezel in the same colours.
@MainActor
private final class CardActionButton: NSView {
    private(set) var kind: AppCardAction = .play
    private let button = NSButton()
    private var glass: NSView?          // NSGlassEffectView on macOS 26 and later
    private static let diameter: CGFloat = 34

    var target: AnyObject? {
        get { button.target }
        set { button.target = newValue }
    }
    var action: Selector? {
        get { button.action }
        set { button.action = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)   // VoiceOver gets the card's custom actions instead

        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.focusRingType = .none
        button.refusesFirstResponder = true
        button.setAccessibilityElement(false)

        let host: NSView
        if #available(macOS 26.0, *) {
            button.isBordered = false
            button.contentTintColor = .white
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = Self.diameter / 2
            glass.contentView = button
            addSubview(glass)
            self.glass = glass
            host = glass
        } else {
            button.bezelStyle = .circular
            button.controlSize = .large
            addSubview(button)
            host = self
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),
            button.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            button.topAnchor.constraint(equalTo: host.topAnchor),
            button.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        if let glass {
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ action: AppCardAction, name: String) {
        kind = action
        let symbol = action == .install ? "arrow.down" : "play.fill"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        toolTip = action == .install ? "Install in Steam" : "Play"
        setAccessibilityLabel((action == .install ? "Install " : "Play ") + name)
        let tint: NSColor = action == .play ? .controlAccentColor : .black
        if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
            // Play: nearly full accent blue that still reads as glass. Install: half-strength black.
            glass.tintColor = tint.withAlphaComponent(action == .play ? 0.85 : 0.5)
        } else {
            button.bezelColor = tint
        }
    }

    // Faded out, the button must not catch a click meant for the card.
    override func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue < 0.5 ? nil : super.hitTest(point)
    }

    override var acceptsFirstResponder: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

@MainActor
final class AppCardView: CapsuleCardView {
    let appID: Int

    /// A plain click: open the detail page.
    var onOpen: (() -> Void)?
    /// Command-click or Shift-click: change the selection instead of opening.
    var onSelectClick: ((NSEvent.ModifierFlags) -> Void)?
    /// A right-click, before the menu opens, so the selection can follow the click.
    var onContextClick: (() -> Void)?
    var onPlayOrInstall: (() -> Void)?
    var onRemove: (() -> Void)?

    private let actionButton = CardActionButton()
    private(set) var action: AppCardAction = .none
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            applySelectionColors()
            updateButtonVisibility(animated: true)
            setAccessibilitySelected(isSelected)
        }
    }

    init(appID: Int, name: String, detail: String) {
        self.appID = appID
        super.init(name: name, detail: detail)

        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        tile.addSubview(actionButton)
        NSLayoutConstraint.activate([
            actionButton.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),
            actionButton.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -8),
        ])
        actionButton.alphaValue = 0
        focusRingType = .none
        setAccessibilityHelp("Shows details. Command-click to select.")
        refreshCustomActions()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Sets the Play/Install button for the current install state.
    func setAction(_ action: AppCardAction) {
        self.action = action
        actionButton.isHidden = action == .none
        actionButton.configure(action == .none ? .play : action, name: name)
        updateButtonVisibility(animated: false)
        refreshCustomActions()
    }

    override func setTexts(name: String, detail: String) {
        super.setTexts(name: name, detail: detail)
        if action != .none { actionButton.configure(action, name: name) }
        refreshCustomActions()
    }

    // MARK: Look

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySelectionColors()
    }

    // Selected: a soft accent wash in place of the card tint. No border.
    private func applySelectionColors() {
        guard isSelected else { return applyCardSurfaceColors() }
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.24).cgColor
        }
    }

    private func updateButtonVisibility(animated: Bool) {
        let show = action != .none && (hovering || isSelected)
        let target: CGFloat = show ? 1 : 0
        guard actionButton.alphaValue != target else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                actionButton.animator().alphaValue = target
            }
        } else {
            actionButton.alphaValue = target
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateButtonVisibility(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateButtonVisibility(animated: true)
    }

    // MARK: Interaction

    // The page's grid owns keyboard focus and handles the keys; a card never takes it.
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift])
        if flags.isEmpty {
            onOpen?()
        } else {
            onSelectClick?(flags)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextClick?()
        return super.menu(for: event)
    }

    @objc private func actionPressed() { onPlayOrInstall?() }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }

    // VoiceOver: Play or Install and Remove, next to the default "show details".
    private func refreshCustomActions() {
        var actions: [NSAccessibilityCustomAction] = []
        switch action {
        case .play:
            actions.append(.init(name: "Play \(name)") { [weak self] in self?.onPlayOrInstall?(); return true })
        case .install:
            actions.append(.init(name: "Install \(name)") { [weak self] in self?.onPlayOrInstall?(); return true })
        case .none:
            break
        }
        actions.append(.init(name: "Remove \(name) from macSteam+") { [weak self] in self?.onRemove?(); return true })
        setAccessibilityCustomActions(actions)
    }
}
