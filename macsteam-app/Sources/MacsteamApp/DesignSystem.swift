// Shared type scale, spacing, colors, and reusable views.

import AppKit

enum Typography {
    static var largeTitle: NSFont { .preferredFont(forTextStyle: .largeTitle) }
    static var sectionHeader: NSFont {
        .preferredFont(forTextStyle: .headline)
    }
    static var body: NSFont { .preferredFont(forTextStyle: .body) }
    static var caption: NSFont { .preferredFont(forTextStyle: .subheadline) }
    static var columnHeader: NSFont {
        let size = NSFont.preferredFont(forTextStyle: .subheadline).pointSize
        return .systemFont(ofSize: size, weight: .semibold)
    }
}

enum Colors {
    // Soft card: a faint tint of the label colour, so it reads on any window
    // background (light, dark, Liquid Glass). No border, no shadow.
    static var cardFill: NSColor {
        NSColor(name: "cardFill") { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return dark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.045)
        }
    }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var quiet: NSColor { .tertiaryLabelColor }
}

enum Metrics {
    static let paneMargin: CGFloat = 24
    static let headerGap: CGFloat = 18
    static let cornerRadius: CGFloat = 10
    /// Width of the centred column on the Steam Setup and Settings pages.
    static let pageColumnWidth: CGFloat = 640
    static let pageSectionSpacing: CGFloat = 22
}

extension NSView {
    func applyCardSurface() {
        wantsLayer = true
        layer?.cornerRadius = Metrics.cornerRadius
        layer?.borderWidth = 0
        applyCardSurfaceColors()
    }

    func applyCardSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            self?.layer?.backgroundColor = Colors.cardFill.cgColor
        }
    }
}

// A plain container on the soft card surface.
class SoftCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        applyCardSurface()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
    }
}

// MARK: - Grouped settings cards

final class SettingRow: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    let control: NSView

    init(title: String, subtitle: String? = nil, control: NSView) {
        self.control = control
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = Typography.body
        titleLabel.textColor = .labelColor
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = Typography.caption
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.isHidden = (subtitle == nil)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        if control.accessibilityLabel()?.isEmpty ?? true {
            control.setAccessibilityLabel(title)
        }
        if let subtitle { control.setAccessibilityHelp(subtitle) }

        let textStack = NSStackView(views: subtitle == nil ? [titleLabel] : [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textStack)
        addSubview(control)

        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsCard.hInset),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: SettingsCard.vInset),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -SettingsCard.vInset),

            control.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: textStack.trailingAnchor, constant: 16),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsCard.hInset),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class SettingsCard: NSView {
    static let hInset: CGFloat = 14
    static let vInset: CGFloat = 10

    /// Rows are usually `SettingRow`s; any view that pins its own content and
    /// sizes itself by constraints can sit in the card (for example a header).
    init(rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        applyCardSurface()

        var previous: NSView?
        for (index, row) in rows.enumerated() {
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            if let previous {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.topAnchor.constraint(equalTo: previous.bottomAnchor),
                    sep.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.hInset),
                    sep.trailingAnchor.constraint(equalTo: trailingAnchor),
                    row.topAnchor.constraint(equalTo: sep.bottomAnchor),
                ])
            } else {
                row.topAnchor.constraint(equalTo: topAnchor).isActive = true
            }
            if index == rows.count - 1 {
                row.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true
            }
            previous = row
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
    }

}

@MainActor
func settingsGroupLabel(_ text: String) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = Typography.sectionHeader
    l.textColor = Colors.secondaryText
    l.translatesAutoresizingMaskIntoConstraints = false
    return l
}

/// A page section: caption above a card, and an optional footnote under it.
@MainActor
func makeSettingsGroup(caption: String, card: NSView, footers: [NSView] = []) -> NSStackView {
    let group = NSStackView(views: [settingsGroupLabel(caption), card] + footers)
    group.orientation = .vertical
    group.alignment = .leading
    group.spacing = 8
    group.translatesAutoresizingMaskIntoConstraints = false
    card.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
    for footer in footers { footer.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
    return group
}

/// A footnote in the card's text column (same left inset as row text).
@MainActor
func makeSettingsFootnote(_ label: NSTextField) -> NSView {
    let box = NSView()
    box.translatesAutoresizingMaskIntoConstraints = false
    label.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(label)
    NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: SettingsCard.hInset),
        label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -SettingsCard.hInset),
        label.topAnchor.constraint(equalTo: box.topAnchor),
        label.bottomAnchor.constraint(equalTo: box.bottomAnchor),
    ])
    return box
}

/// A scrolling page with a top-aligned, centred column of sections. Shared by
/// Steam Setup and Settings so the two pages lay out identically.
@MainActor
func makeSettingsPage(sections: [NSView]) -> NSScrollView {
    let (scroll, document) = makePageScroll()
    let page = NSStackView(views: sections)
    page.orientation = .vertical
    page.alignment = .leading
    page.spacing = Metrics.pageSectionSpacing
    page.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(page)

    let M = Metrics.paneMargin
    let preferredWidth = page.widthAnchor.constraint(equalToConstant: Metrics.pageColumnWidth)
    preferredWidth.priority = .defaultHigh
    var constraints = [
        page.topAnchor.constraint(equalTo: document.topAnchor, constant: M),
        page.centerXAnchor.constraint(equalTo: document.centerXAnchor),
        page.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: M),
        page.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -M),
        page.widthAnchor.constraint(lessThanOrEqualToConstant: Metrics.pageColumnWidth),
        preferredWidth,
        page.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -M),
    ]
    for child in sections { constraints.append(child.widthAnchor.constraint(equalTo: page.widthAnchor)) }
    NSLayoutConstraint.activate(constraints)
    return scroll
}

@MainActor
func presentAlert(_ title: String, _ message: String, style: NSAlert.Style = .informational) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    a.alertStyle = style
    a.runModal()
}

@MainActor
func presentAppManagementAlert() {
    let a = NSAlert()
    a.messageText = "macSteam needs permission to modify apps"
    a.informativeText = "Enable macSteam under Privacy & Security \u{203A} App Management, "
        + "then try again."
    a.alertStyle = .warning
    a.addButton(withTitle: "Open Settings")
    a.addButton(withTitle: "Cancel")
    guard a.runModal() == .alertFirstButtonReturn else { return }
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
        NSWorkspace.shared.open(url)
    }
}

@MainActor
func makeScrollView(horizontalScroller: Bool = false) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = horizontalScroller
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    return scroll
}

@MainActor
func makeButton(title: String, target: Any?, action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.translatesAutoresizingMaskIntoConstraints = false
    b.bezelStyle = .rounded
    b.controlSize = .regular
    return b
}

enum StatusTone {
    case ok
    case warn
    case bad
    case neutral

    var color: NSColor {
        switch self {
        case .ok: return .systemGreen
        case .warn: return .systemOrange
        case .bad: return .systemRed
        case .neutral: return .tertiaryLabelColor
        }
    }
    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .warn, .bad: return "exclamationmark.triangle.fill"
        case .neutral: return "minus"
        }
    }
}

let deleteKeyCodes: Set<UInt16> = [51, 117]

// MARK: - Empty state

final class EmptyStateView: NSStackView {
    init(symbol: String, prompt: String, hint: String) {
        super.init(frame: .zero)

        let glyph = NSImageView()
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 34, weight: .regular)
        glyph.contentTintColor = Colors.quiet
        glyph.setAccessibilityElement(false)

        let promptLabel = NSTextField(labelWithString: prompt)
        promptLabel.font = Typography.body
        promptLabel.textColor = Colors.secondaryText
        promptLabel.alignment = .center

        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = Typography.caption
        hintLabel.textColor = Colors.quiet
        hintLabel.alignment = .center

        orientation = .vertical
        alignment = .centerX
        spacing = 4
        setViews([glyph, promptLabel, hintLabel], in: .center)
        setCustomSpacing(8, after: glyph)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
}
