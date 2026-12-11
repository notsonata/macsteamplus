// Import drop targets and delete-key table
import AppKit

@MainActor
final class DeletingTableView: NSTableView {
    var onDeleteKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if deleteKeyCodes.contains(event.keyCode) { onDeleteKey?(); return }
        super.keyDown(with: event)
    }
}

@MainActor
private func draggedImportURLs(in sender: NSDraggingInfo) -> [URL] {
    let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return urls?.filter {
        ["zip", "lua"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath
    } ?? []
}

class ImportDropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var isEnabled = true

    var isTargeted = false

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEnabled, !draggedImportURLs(in: sender).isEmpty else { return [] }
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        let sources = draggedImportURLs(in: sender)
        guard isEnabled, !sources.isEmpty else { return false }
        onDrop?(sources)
        return true
    }
}

// MARK: - Empty-state well

final class DropZoneView: ImportDropView {
    var onActivate: (() -> Void)?

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.5
            if !isEnabled, window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }

    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "Drop Zips, Folders, or .lua Files Here")
    private let contentStack = NSStackView()
    // Dashed outline that marks the zone as a drop target.
    private let dashBorder = CAShapeLayer()

    // A short strip on a soft card, for pages where the zone shares space with
    // other sections.
    var isCompact = false {
        didSet {
            contentStack.orientation = isCompact ? .horizontal : .vertical
            contentStack.spacing = isCompact ? 10 : 2
            glyph.symbolConfiguration = .init(pointSize: isCompact ? 20 : 26, weight: .regular)
            applyAppearance()
        }
    }

    override var isTargeted: Bool { didSet { applyAppearance() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.cornerRadius
        focusRingType = .exterior

        dashBorder.fillColor = nil
        dashBorder.lineWidth = 1.5
        dashBorder.lineDashPattern = [6, 4]
        layer?.addSublayer(dashBorder)

        glyph.image = NSImage(systemSymbolName: "arrow.down.doc",
                              accessibilityDescription: "Drop files")
        glyph.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        glyph.translatesAutoresizingMaskIntoConstraints = false

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Typography.sectionHeader
        label.alignment = .center

        contentStack.setViews([glyph, label], in: .center)
        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 2
        contentStack.setCustomSpacing(6, after: glyph)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])

        registerForDraggedTypes([.fileURL])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Choose files to import")
        setAccessibilityHelp("Drop unlock zips or lua files here, or activate to browse.")
        glyph.setAccessibilityElement(false)

        applyAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: keyboard + focus

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Metrics.cornerRadius, yRadius: Metrics.cornerRadius).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }

    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers
        if isEnabled, key == " " || key == "\r" {
            activate()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { activate() } else { super.mouseDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        activate()
        return true
    }

    private func activate() {
        window?.makeFirstResponder(self)
        onActivate?()
    }

    override func layout() {
        super.layout()
        let inset = dashBorder.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let radius = max(0, min(Metrics.cornerRadius - inset, rect.width / 2, rect.height / 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dashBorder.frame = bounds
        dashBorder.path = rect.width > 0 && rect.height > 0
            ? CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            : nil
        CATransaction.commit()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            let accent = NSColor.controlAccentColor
            let resting: NSColor = isCompact ? Colors.cardFill : .clear
            layer?.backgroundColor = isTargeted
                ? accent.withAlphaComponent(0.12).cgColor
                : resting.cgColor
            dashBorder.strokeColor = isTargeted
                ? accent.cgColor
                : NSColor.secondaryLabelColor.withAlphaComponent(0.45).cgColor
            glyph.contentTintColor = isTargeted ? accent : .secondaryLabelColor
            label.textColor = isTargeted ? .labelColor : .secondaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }
}

// MARK: - Loaded-state list drop target

final class PaneDropView: ImportDropView {
    override var isTargeted: Bool { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.cornerRadius
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    // The review card: a soft card at rest, tinted while a drag is over it.
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            let accent = NSColor.controlAccentColor
            layer?.backgroundColor = isTargeted
                ? accent.withAlphaComponent(0.12).cgColor
                : Colors.cardFill.cgColor
        }
    }
}
