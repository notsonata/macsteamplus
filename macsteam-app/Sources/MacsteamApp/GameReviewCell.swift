// Import review game row
import AppKit

final class GameReviewCell: NSTableCellView {
    static let artInset: CGFloat = 8
    static let artAspect: CGFloat = 460.0 / 215.0

    static func reuseID(for rowHeight: CGFloat) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("GameReviewCell-\(Int(rowHeight))")
    }

    private let tileHeight: CGFloat
    private let tileWidth: CGFloat

    private let tile = NSView()
    private let glyph = NSImageView()
    private let artView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let markerLabel = NSTextField(labelWithString: "")

    private var drmPill: PillView?
    private var textStack: NSStackView!
    private var pillConstraints: [NSLayoutConstraint] = []
    private(set) var drm: ExternalDRM?
    private var title = ""
    private var summary = ""
    private var importable = true

    private let removeButton = NSButton()
    private var hoverArea: NSTrackingArea?
    var onRemove: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier, rowHeight: CGFloat) {
        self.tileHeight = rowHeight - 2 * Self.artInset
        self.tileWidth = (self.tileHeight * Self.artAspect).rounded()
        super.init(frame: .zero)
        self.identifier = identifier
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 6
        tile.layer?.masksToBounds = true
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.setContentHuggingPriority(.required, for: .horizontal)

        glyph.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        glyph.contentTintColor = Colors.secondaryText
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.setAccessibilityElement(false)

        artView.imageScaling = .scaleProportionallyUpOrDown
        artView.translatesAutoresizingMaskIntoConstraints = false
        artView.isHidden = true
        artView.setAccessibilityElement(false)

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = Typography.body
        summaryLabel.textColor = Colors.secondaryText
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        markerLabel.font = .systemFont(ofSize: 11, weight: .medium)
        markerLabel.textColor = Colors.secondaryText
        markerLabel.alignment = .right
        markerLabel.translatesAutoresizingMaskIntoConstraints = false
        markerLabel.setContentHuggingPriority(.required, for: .horizontal)
        markerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        removeButton.isBordered = false
        removeButton.bezelStyle = .regularSquare
        removeButton.imagePosition = .imageOnly
        removeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove game")
        removeButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        removeButton.contentTintColor = Colors.quiet
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        removeButton.alphaValue = 0
        removeButton.toolTip = "Remove game from the review"
        removeButton.setAccessibilityLabel("Remove game")

        let text = NSStackView(views: [titleLabel, summaryLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        textStack = text

        tile.addSubview(glyph)
        tile.addSubview(artView)
        addSubview(tile)
        addSubview(text)
        addSubview(markerLabel)
        addSubview(removeButton)

        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: tileWidth),
            tile.heightAnchor.constraint(equalToConstant: tileHeight),

            glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),

            artView.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            artView.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            artView.topAnchor.constraint(equalTo: tile.topAnchor),
            artView.bottomAnchor.constraint(equalTo: tile.bottomAnchor),

            text.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 14),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: markerLabel.leadingAnchor, constant: -8),

            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            markerLabel.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -8),
            markerLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTileColor()
    }

    private func applyTileColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            self?.tile.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTileColor()
    }

    func configure(appID: Int?,
                   title: String,
                   summary: String,
                   importable: Bool,
                   cachedName: String?,
                   cachedImage: NSImage?,
                   drm: ExternalDRM? = nil) {
        setArt(cachedImage)

        let shown = (cachedName?.isEmpty == false) ? cachedName! : title
        titleLabel.stringValue = shown
        titleLabel.textColor = importable ? .labelColor : .secondaryLabelColor
        glyph.contentTintColor = importable ? Colors.secondaryText : Colors.quiet
        summaryLabel.stringValue = summary

        markerLabel.stringValue = importable ? "" : "Can’t import"
        markerLabel.textColor = importable ? Colors.secondaryText : .secondaryLabelColor

        self.title = shown
        self.summary = summary
        self.importable = importable
        setDRM(drm)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateAccessibilityLabel()
    }

    func setName(_ name: String) {
        guard !name.isEmpty else { return }
        titleLabel.stringValue = name
        title = name
        updateAccessibilityLabel()
    }

    /// Shows a compact badge for Denuvo or other third-party DRM on importable rows.
    /// Nil, an account-only notice, or a non-importable row removes it.
    func setDRM(_ drm: ExternalDRM?) {
        let shown = (importable && drm?.isOutsideDRM == true) ? drm : nil
        self.drm = shown
        drmPill?.removeFromSuperview()
        NSLayoutConstraint.deactivate(pillConstraints)
        pillConstraints = []
        drmPill = nil
        if let shown {
            let pill = makeDRMPill(shown, font: .systemFont(ofSize: 11, weight: .semibold), hPad: 7, vPad: 2)
            addSubview(pill)
            drmPill = pill
            // Also keeps the title and summary clear of the pill.
            pillConstraints = [
                pill.trailingAnchor.constraint(equalTo: markerLabel.leadingAnchor, constant: -8),
                pill.centerYAnchor.constraint(equalTo: centerYAnchor),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -8),
            ]
            NSLayoutConstraint.activate(pillConstraints)
        }
        updateAccessibilityLabel()
    }

    private func updateAccessibilityLabel() {
        guard !title.isEmpty else { return }
        var label = importable ? "\(title). \(summary)." : "\(title). \(summary). Can’t import."
        if let drm { label += " \(drm.accessibilitySummary)" }
        setAccessibilityLabel(label)
    }

    func setArt(_ image: NSImage?) {
        artView.image = image
        artView.isHidden = (image == nil)
        glyph.isHidden = (image != nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setArt(nil)
        setDRM(nil)
        onRemove = nil
        removeButton.alphaValue = 0
    }

    @objc private func removeClicked() {
        onRemove?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { revealRemove(true) }
    override func mouseExited(with event: NSEvent) { revealRemove(false) }

    private func revealRemove(_ shown: Bool) {
        let target: CGFloat = shown ? 1 : 0
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            removeButton.alphaValue = target
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            removeButton.animator().alphaValue = target
        }
    }
}
