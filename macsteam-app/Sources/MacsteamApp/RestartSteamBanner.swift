// The non-modal "Restart Steam to see your new games" banner at the top of the Import page.
import AppKit

@MainActor
final class RestartSteamBanner: SoftCardView {
    enum State: Equatable {
        case offer
        case restarting
        case restarted
        case failed(String)
    }

    var onRestart: (() -> Void)?
    var onDismiss: (() -> Void)?
    private(set) var state: State = .offer

    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    let restartButton = makeButton(title: "Restart Steam", target: nil, action: #selector(restartTapped))
    let dismissButton = NSButton()

    static let offerText = "Restart Steam to see your new games"
    static let restartingText = "Restarting Steam…"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        glyph.image = NSImage(systemSymbolName: "arrow.clockwise.circle.fill",
                              accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        glyph.contentTintColor = .controlAccentColor
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.setAccessibilityElement(false)

        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel("Restarting Steam")

        restartButton.target = self
        restartButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        dismissButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        dismissButton.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        dismissButton.isBordered = false
        dismissButton.contentTintColor = Colors.secondaryText
        dismissButton.target = self
        dismissButton.action = #selector(dismissTapped)
        dismissButton.toolTip = "Dismiss"
        dismissButton.setAccessibilityLabel("Dismiss")
        dismissButton.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [glyph, label, spinner, restartButton, dismissButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.setCustomSpacing(14, after: label)
        row.setCustomSpacing(14, after: spinner)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            dismissButton.widthAnchor.constraint(equalToConstant: 20),
        ])
        setState(.offer)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setState(_ newState: State) {
        state = newState
        switch newState {
        case .offer:
            label.stringValue = Self.offerText
            restartButton.isHidden = false
            restartButton.isEnabled = true
            spinner.stopAnimation(nil)
        case .restarting:
            label.stringValue = Self.restartingText
            restartButton.isHidden = true
            spinner.startAnimation(nil)
        case .restarted:
            label.stringValue = SteamRestartResult.restarted.message
            restartButton.isHidden = true
            spinner.stopAnimation(nil)
        case .failed(let message):
            label.stringValue = message
            restartButton.isHidden = true
            spinner.stopAnimation(nil)
        }
        label.toolTip = label.stringValue
        label.setAccessibilityLabel(label.stringValue)
        // Not while a restart is running: closing the banner would orphan its result.
        dismissButton.isEnabled = newState != .restarting
    }

    @objc private func restartTapped() { onRestart?() }
    @objc private func dismissTapped() { onDismiss?() }
}
