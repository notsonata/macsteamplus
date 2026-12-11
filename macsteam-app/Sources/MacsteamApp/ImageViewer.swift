// A large image viewer laid over the window: full-size header art and
// screenshots with previous/next arrows. Closes with Esc, the close button
// or a click outside the image.
import AppKit

@MainActor
final class ImageViewer {
    struct Item {
        let url: String
        /// Shown (dimmed, with a spinner) until the full image arrives.
        let placeholder: NSImage?
        let label: String
    }

    private static var current: ImageViewer?

    /// Opens the viewer over `window` at `index`, replacing one already open.
    static func present(over window: NSWindow, items: [Item], index: Int) {
        guard items.indices.contains(index) else { return }
        current?.close()
        let viewer = ImageViewer(parent: window, items: items, index: index)
        current = viewer
        viewer.show()
    }

    static var isOpen: Bool { current != nil }

    private let parent: NSWindow
    private let panel: ViewerPanel
    private let view: ImageViewerView
    private let items: [Item]
    private var index: Int
    private var images: [Int: NSImage] = [:]
    private var failed: Set<Int> = []
    private var loadTask: Task<Void, Never>?
    private var preloadTasks: [Task<Void, Never>] = []
    private weak var previousResponder: NSResponder?
    private var observers: [NSObjectProtocol] = []

    private init(parent: NSWindow, items: [Item], index: Int) {
        self.parent = parent
        self.items = items
        self.index = index
        panel = ViewerPanel(contentRect: parent.frame, styleMask: [.borderless],
                            backing: .buffered, defer: false)
        view = ImageViewerView(frame: NSRect(origin: .zero, size: parent.frame.size))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = view
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setAccessibilityLabel("Image viewer")

        view.onClose = { [weak self] in self?.close() }
        view.onStep = { [weak self] delta in self?.step(delta) }
        view.cornerRadius = Self.windowCornerRadius
    }

    // Close to the system window's corner so the dimmed layer lines up with it.
    private static var windowCornerRadius: CGFloat {
        if #available(macOS 26.0, *) { return 16 }
        return 10
    }

    private func show() {
        previousResponder = parent.firstResponder
        panel.setFrame(parent.frame, display: false)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)

        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.panel.setFrame(self.parent.frame, display: true)
                }
            })
        }
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
        display()
    }

    func close() {
        guard Self.current === self else { return }
        Self.current = nil
        loadTask?.cancel()
        preloadTasks.forEach { $0.cancel() }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        parent.removeChildWindow(panel)
        panel.orderOut(nil)
        parent.makeKeyAndOrderFront(nil)
        if let previousResponder { parent.makeFirstResponder(previousResponder) }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard items.indices.contains(next) else { return }
        index = next
        display()
    }

    private func display() {
        let item = items[index]
        view.setCounter(items.count > 1 ? "\(index + 1) of \(items.count)" : "", caption: item.label)
        view.setNavigation(canGoBack: index > 0, canGoForward: index < items.count - 1)
        loadTask?.cancel()
        if let image = images[index] {
            view.show(image: image, loading: false, failed: false)
            preloadNeighbours()
        } else {
            view.show(image: item.placeholder, loading: !failed.contains(index), failed: failed.contains(index))
            let shown = index
            loadTask = Task { [weak self] in
                let image = await Self.fetch(item.url)
                guard let self, !Task.isCancelled else { return }
                if let image { self.images[shown] = image } else { self.failed.insert(shown) }
                guard self.index == shown else { return }
                self.view.show(image: image ?? item.placeholder, loading: false, failed: image == nil)
                self.preloadNeighbours()
            }
        }
        NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [
            .announcement: items.count > 1 ? "\(item.label), \(index + 1) of \(items.count)" : item.label,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func preloadNeighbours() {
        preloadTasks.forEach { $0.cancel() }
        preloadTasks = [index + 1, index - 1].filter { items.indices.contains($0) && images[$0] == nil }
            .map { neighbour in
                let url = items[neighbour].url
                return Task { [weak self] in
                    guard let image = await Self.fetch(url), let self, !Task.isCancelled else { return }
                    self.images[neighbour] = image
                }
            }
    }

    private static func fetch(_ url: String) async -> NSImage? {
        guard let data = await SteamStoreClient.shared.imageData(for: url, persist: false) else { return nil }
        return NSImage(data: data)
    }
}

// A borderless panel that can take key status, so Esc and the arrow keys reach it.
private final class ViewerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// Draws the image aspect-fit inside its bounds.
private final class ImageCanvas: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var dimmed = false { didSet { needsDisplay = true } }

    var imageRect: NSRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height).integral
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let rect = imageRect
        NSGraphicsContext.current?.imageInterpolation = .high
        let clip = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: dimmed ? 0.45 : 1)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class ImageViewerView: NSView {
    var onClose: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var cornerRadius: CGFloat = 10 { didSet { layer?.cornerRadius = cornerRadius } }

    private let canvas = ImageCanvas()
    private let spinner = NSProgressIndicator()
    private let errorLabel = NSTextField(labelWithString: "Couldn’t load the full-size image.")
    private let captionLabel = NSTextField(labelWithString: "")
    private let counterLabel = NSTextField(labelWithString: "")
    private var closeButton: NSButton!
    private var previousButton: NSButton!
    private var nextButton: NSButton!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        build()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Image viewer")
    }
    required init?(coder: NSCoder) { fatalError() }

    private func roundButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                              target: self, action: action)
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 30, weight: .regular)
            .applying(.init(paletteColors: [.white, NSColor.white.withAlphaComponent(0.22)]))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setAccessibilityLabel(label)
        button.toolTip = label
        return button
    }

    private func build() {
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        addSubview(canvas)

        closeButton = roundButton("xmark.circle.fill", "Close", #selector(closeAction))
        previousButton = roundButton("chevron.left.circle.fill", "Previous image", #selector(previousAction))
        nextButton = roundButton("chevron.right.circle.fill", "Next image", #selector(nextAction))
        closeButton.keyEquivalent = "\u{1b}"

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.setAccessibilityLabel("Loading image")

        errorLabel.font = Typography.body
        errorLabel.textColor = NSColor.white.withAlphaComponent(0.8)
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.isHidden = true

        captionLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        captionLabel.textColor = .white
        counterLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        counterLabel.textColor = NSColor.white.withAlphaComponent(0.7)
        let footer = NSStackView(views: [captionLabel, counterLabel])
        footer.orientation = .horizontal
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false

        for view in [spinner, errorLabel, footer, previousButton!, nextButton!, closeButton!] as [NSView] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: topAnchor, constant: 56),
            canvas.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -14),
            canvas.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 14),
            canvas.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -14),
            previousButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            previousButton.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            nextButton.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            spinner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            errorLabel.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            errorLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 6),
            footer.centerXAnchor.constraint(equalTo: centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
    }

    func show(image: NSImage?, loading: Bool, failed: Bool) {
        canvas.image = image
        canvas.dimmed = loading
        canvas.setAccessibilityLabel(captionLabel.stringValue)
        if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        errorLabel.isHidden = !failed
    }

    func setCounter(_ counter: String, caption: String) {
        counterLabel.stringValue = counter
        counterLabel.isHidden = counter.isEmpty
        captionLabel.stringValue = caption
    }

    func setNavigation(canGoBack: Bool, canGoForward: Bool) {
        previousButton.isHidden = !canGoBack && !canGoForward
        nextButton.isHidden = previousButton.isHidden
        previousButton.isEnabled = canGoBack
        nextButton.isEnabled = canGoForward
        previousButton.alphaValue = canGoBack ? 1 : 0.3
        nextButton.alphaValue = canGoForward ? 1 : 0.3
    }

    @objc private func closeAction() { onClose?() }
    @objc private func previousAction() { onStep?(-1) }
    @objc private func nextAction() { onStep?(1) }

    // MARK: Events

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onClose?()          // Esc
        case 123: onStep?(-1)        // ←
        case 124: onStep?(1)         // →
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    // A click anywhere but on the image closes the viewer.
    override func mouseDown(with event: NSEvent) {
        let point = canvas.convert(event.locationInWindow, from: nil)
        if canvas.image == nil || !canvas.imageRect.contains(point) { onClose?() }
    }

    // Swallow scrolling so the page underneath doesn't move.
    override func scrollWheel(with event: NSEvent) {}
}
