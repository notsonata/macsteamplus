// Small building blocks for the store preview and the game grids: pills and badges,
// a wrapping flow, an adaptive grid, clickable image tiles and the soft card
// that holds the fetch controls.
import AppKit

// MARK: - Soft card

/// "Get This Game": a caption over a soft card that holds the fetch controls.
@MainActor
func makeGetThisGameSection(_ controls: NSView) -> NSStackView {
    let caption = settingsGroupLabel("Get This Game")
    let card = SoftCardView()
    controls.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(controls)
    NSLayoutConstraint.activate([
        controls.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
        controls.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
        controls.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        controls.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
    ])
    let section = NSStackView(views: [caption, card])
    section.orientation = .vertical
    section.alignment = .leading
    section.spacing = 8
    section.translatesAutoresizingMaskIntoConstraints = false
    card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
    section.setAccessibilityElement(true)
    section.setAccessibilityRole(.group)
    section.setAccessibilityLabel("Get This Game")
    return section
}

// MARK: - Pills and badges

/// A rounded label: a genre or tag pill, or a price or score badge. An optional
/// leading SF Symbol tints per tone.
final class PillView: NSView {
    enum Tone { case neutral, accent, positive, warning, critical, custom(NSColor, text: NSColor) }

    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let tone: Tone

    init(_ text: String, tone: Tone = .neutral, font: NSFont = .systemFont(ofSize: 11, weight: .medium),
         hPad: CGFloat = 8, vPad: CGFloat = 3, symbol: String? = nil) {
        self.tone = tone
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        label.stringValue = text
        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
        addSubview(label)
        var constraints = [
            label.topAnchor.constraint(equalTo: topAnchor, constant: vPad),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vPad),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hPad),
        ]
        if let symbol {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: max(9, font.pointSize - 1), weight: .semibold)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            icon.setAccessibilityElement(false)
            addSubview(icon)
            constraints += [
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad))
        }
        NSLayoutConstraint.activate(constraints)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        label.setAccessibilityElement(false)
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.height / 2, 8)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            switch tone {
            case .neutral:
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                label.textColor = .secondaryLabelColor
                icon.contentTintColor = .secondaryLabelColor
            case .accent:
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
                label.textColor = .labelColor
                icon.contentTintColor = .controlAccentColor
            case .positive:
                layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.85).cgColor
                label.textColor = .white
                icon.contentTintColor = .white
            case .warning:
                layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.20).cgColor
                label.textColor = .labelColor
                icon.contentTintColor = .systemOrange
            case .critical:
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.20).cgColor
                label.textColor = .labelColor
                icon.contentTintColor = .systemRed
            case .custom(let fill, let text):
                layer?.backgroundColor = fill.cgColor
                label.textColor = text
                icon.contentTintColor = text
            }
        }
    }
}

/// A pill for a third-party DRM or account notice, tinted by severity.
@MainActor
func makeDRMPill(_ drm: ExternalDRM,
                 font: NSFont = .systemFont(ofSize: 12, weight: .semibold),
                 hPad: CGFloat = 8, vPad: CGFloat = 3) -> PillView {
    let tone: PillView.Tone
    let symbol: String
    switch drm.severity {
    case .critical: tone = .critical; symbol = "exclamationmark.shield.fill"
    case .warning: tone = .warning; symbol = "lock.shield.fill"
    case .info: tone = .neutral; symbol = "info.circle.fill"
    }
    let pill = PillView(drm.badgeLabel, tone: tone, font: font, hPad: hPad, vPad: vPad, symbol: symbol)
    pill.toolTip = drm.detailText ?? drm.summaryText
    pill.setAccessibilityLabel(drm.isOutsideDRM ? "Third-party DRM: \(drm.badgeLabel)" : "Third-party account: \(drm.badgeLabel)")
    return pill
}

/// A flat, soft-tinted card that explains a game's third-party DRM or account
/// requirement. Hidden until `apply` is given a notice. Informs only.
@MainActor
final class DRMNoticeView: NSView {
    private let icon = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var drm: ExternalDRM?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        isHidden = true

        icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.setAccessibilityElement(false)

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.isSelectable = false
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = Colors.secondaryText
        detailLabel.isSelectable = false
        detailLabel.isHidden = true
        for label in [titleLabel, detailLabel] {
            label.lineBreakMode = .byWordWrapping
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setAccessibilityElement(false)
        }

        let texts = NSStackView(views: [titleLabel, detailLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(texts)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            texts.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            texts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            texts.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            texts.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the notice, or hides the card for nil.
    func apply(_ drm: ExternalDRM?) {
        self.drm = drm
        guard let drm else {
            isHidden = true
            setAccessibilityElement(false)
            return
        }
        isHidden = false
        titleLabel.stringValue = drm.summaryText
        detailLabel.stringValue = drm.detailText ?? ""
        detailLabel.isHidden = drm.detailText == nil
        applyColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(drm.accessibilitySummary)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        guard let drm else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            switch drm.severity {
            case .critical:
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.11).cgColor
                icon.image = NSImage(systemSymbolName: "exclamationmark.shield.fill", accessibilityDescription: nil)
                icon.contentTintColor = .systemRed
            case .warning:
                layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.11).cgColor
                icon.image = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)
                icon.contentTintColor = .systemOrange
            case .info:
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
                icon.image = NSImage(systemSymbolName: "info.circle.fill", accessibilityDescription: nil)
                icon.contentTintColor = Colors.secondaryText
            }
        }
    }
}

/// A soft translucent pill with a small glyph, for a status over card art. The dark
/// fill keeps it readable on any art, in light and dark mode; no border.
final class CardBadgeView: NSView {
    init(_ text: String, symbol: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setAccessibilityElement(false)

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)

        addSubview(icon)
        addSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

/// Lays its subviews out in rows, wrapping at the view's width.
final class FlowLayoutView: NSView {
    var hSpacing: CGFloat = 6
    var vSpacing: CGFloat = 6
    var centerItemsVertically = false
    private var measuredHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        subviews.forEach { $0.removeFromSuperview() }
        for view in views {
            let size = view.fittingSize
            view.translatesAutoresizingMaskIntoConstraints = true
            view.frame = NSRect(origin: .zero, size: size)
            addSubview(view)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measuredHeight)
    }

    override func layout() {
        super.layout()
        let height = arrange(width: bounds.width, apply: true)
        if abs(height - measuredHeight) > 0.5 {
            measuredHeight = height
            invalidateIntrinsicContentSize()
        }
    }

    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        guard width > 0, !subviews.isEmpty else { return 0 }
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var row: [(NSView, CGFloat, NSSize)] = []

        func flushRow() {
            if apply {
                for (view, itemX, size) in row {
                    let dy = centerItemsVertically ? ((rowHeight - size.height) / 2).rounded() : 0
                    view.frame = NSRect(x: itemX, y: y + dy, width: size.width, height: size.height)
                }
            }
            row.removeAll(keepingCapacity: true)
        }

        for view in subviews {
            var size = view.fittingSize
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                flushRow()
                x = 0
                y += rowHeight + vSpacing
                rowHeight = 0
            }
            row.append((view, x, size))
            x += size.width + hSpacing
            rowHeight = max(rowHeight, size.height)
        }
        flushRow()
        return y + rowHeight
    }
}

// MARK: - Adaptive grid

/// A grid of equal tiles. With `fixedColumns` it keeps that many columns; otherwise
/// it fits as many columns of at least `minItemWidth` as the width allows.
/// `itemHeight` turns a tile width into its height.
final class AdaptiveGridView: NSView {
    var fixedColumns: Int?
    var minItemWidth: CGFloat = 200
    var spacing: CGFloat = 12
    var itemHeight: (CGFloat) -> CGFloat = { $0 * 9 / 16 }
    private var measuredHeight: CGFloat = 0
    private(set) var items: [NSView] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        items.forEach { $0.removeFromSuperview() }
        items = []
        append(views)
    }

    func append(_ views: [NSView]) {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
            items.append(view)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measuredHeight)
    }

    var columnCount: Int {
        if let fixedColumns { return max(1, fixedColumns) }
        return max(1, Int((bounds.width + spacing) / (minItemWidth + spacing)))
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        let columns = columnCount
        let tileWidth = ((width - spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let tileHeight = itemHeight(tileWidth).rounded()
        for (index, view) in items.enumerated() {
            let row = index / columns, column = index % columns
            view.frame = NSRect(x: CGFloat(column) * (tileWidth + spacing),
                                y: CGFloat(row) * (tileHeight + spacing),
                                width: tileWidth, height: tileHeight)
        }
        let rows = (items.count + columns - 1) / columns
        let height = rows == 0 ? 0 : CGFloat(rows) * tileHeight + CGFloat(rows - 1) * spacing
        if abs(height - measuredHeight) > 0.5 {
            measuredHeight = height
            invalidateIntrinsicContentSize()
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }
}

// MARK: - Capsule card

/// A game in a grid: a soft card with header art on top, then a name and a second
/// line. The Import Apps page and the Apps page both build on it, so the two grids share one
/// look. A subclass adds its own data and extras; clicks, Space and Return call
/// `onPress`.
@MainActor
class CapsuleCardView: NSView {
    static let minWidth: CGFloat = 190
    static let textHeight: CGFloat = 52
    static func height(forWidth width: CGFloat) -> CGFloat {
        (width * 215.0 / 460.0).rounded() + textHeight
    }

    var onPress: (() -> Void)?

    /// The art area. A subclass can add overlays to it.
    let tile = NSView()
    private let glyph = NSImageView()
    private let art = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private(set) var name = ""
    private(set) var detail = ""

    init(name: String, detail: String) {
        super.init(frame: .zero)
        applyCardSurface()
        layer?.masksToBounds = true
        build()
        setTexts(name: name, detail: detail)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        tile.wantsLayer = true
        tile.translatesAutoresizingMaskIntoConstraints = false

        glyph.image = NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        glyph.contentTintColor = Colors.quiet
        glyph.translatesAutoresizingMaskIntoConstraints = false

        art.imageScaling = .scaleAxesIndependently
        art.translatesAutoresizingMaskIntoConstraints = false
        art.isHidden = true

        tile.addSubview(glyph)
        tile.addSubview(art)

        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = Typography.caption
        detailLabel.textColor = Colors.secondaryText
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(tile)
        addSubview(nameLabel)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo: topAnchor),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: trailingAnchor),
            tile.heightAnchor.constraint(equalTo: tile.widthAnchor, multiplier: 215.0 / 460.0),
            glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            art.topAnchor.constraint(equalTo: tile.topAnchor),
            art.bottomAnchor.constraint(equalTo: tile.bottomAnchor),
            art.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            art.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            nameLabel.topAnchor.constraint(equalTo: tile.bottomAnchor, constant: 9),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        applyColors()
    }

    func setTexts(name: String, detail: String) {
        self.name = name
        self.detail = detail
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        detailLabel.stringValue = detail
        setAccessibilityLabel(accessibilityDescriptionText)
    }

    /// What VoiceOver reads for the card. A subclass can add to it.
    var accessibilityDescriptionText: String {
        let base = detail.isEmpty ? name : "\(name), \(detail)"
        return badgeText.map { "\(base), \($0)" } ?? base
    }

    /// A small status pill over the top-right corner of the art, e.g. "In Library".
    /// Nil removes it.
    private(set) var badgeText: String?
    private var badgeView: CardBadgeView?

    func setBadge(_ text: String?, symbol: String = "checkmark") {
        guard text != badgeText else { return }
        badgeText = text
        badgeView?.removeFromSuperview()
        badgeView = nil
        if let text {
            let badge = CardBadgeView(text, symbol: symbol)
            tile.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.topAnchor.constraint(equalTo: tile.topAnchor, constant: 8),
                badge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),
                badge.leadingAnchor.constraint(greaterThanOrEqualTo: tile.leadingAnchor, constant: 8),
            ])
            badgeView = badge
        }
        setAccessibilityLabel(accessibilityDescriptionText)
    }

    func setArt(_ image: NSImage) {
        art.image = image
        art.isHidden = false
        glyph.isHidden = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            tile.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        }
    }

    // MARK: Interaction

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }

    override func keyDown(with event: NSEvent) {
        // Space or Return presses the card.
        if event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            onPress?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Metrics.cornerRadius, yRadius: Metrics.cornerRadius).fill()
    }
}

// MARK: - Clickable image

/// An image tile that acts as a button: it fills its bounds (aspect fill), shows a
/// placeholder glyph until the image arrives, and presses on click, Space or Return.
final class ImageTileButton: NSView {
    var onPress: (() -> Void)?
    var cornerRadius: CGFloat = 6 { didSet { layer?.cornerRadius = cornerRadius } }

    private let glyph = NSImageView()
    private let imageLayer = CALayer()
    private(set) var image: NSImage?

    init(label: String, glyphName: String = "photo") {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        layer?.addSublayer(imageLayer)

        glyph.image = NSImage(systemSymbolName: glyphName, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        glyph.contentTintColor = Colors.quiet
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        NSLayoutConstraint.activate([
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        toolTip = label
        focusRingType = .default
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: NSImage?) {
        self.image = image
        glyph.isHidden = image != nil
        let scale = window?.backingScaleFactor ?? 2
        imageLayer.contents = image?.layerContents(forContentsScale: scale)
        imageLayer.contentsScale = scale
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            onPress?()
        } else {
            super.keyDown(with: event)
        }
    }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
}
