import AppKit
import UniformTypeIdentifiers

final class WindowsToolsViewController: NSViewController {
    private var patchButton: NSButton!
    private var spinner: NSProgressIndicator!
    private var statusLabel: NSTextField!

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 460))
        let title = NSTextField(labelWithString: "Windows Game Tools")
        title.font = Typography.largeTitle

        let description = NSTextField(wrappingLabelWithString:
            "For Windows games installed through NotProton, Steamless can remove SteamStub from a selected .exe. "
            + "The original is saved as .steamless.bak before replacement. Mono is required to run Steamless on macOS.")
        description.font = Typography.body
        description.textColor = .secondaryLabelColor

        patchButton = makeButton(title: "Choose Windows Executable…", target: self,
                                 action: #selector(chooseExecutable))

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = Typography.body
        statusLabel.textColor = .secondaryLabelColor

        let actions = NSStackView(views: [patchButton, spinner])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 12

        let stack = NSStackView(views: [title, description, actions, statusLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(18, after: description)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.paneMargin),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.paneMargin),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -Metrics.paneMargin),
            description.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        view = root
    }

    @objc private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.prompt = "Choose Executable"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let exe = UTType(filenameExtension: "exe") { panel.allowedContentTypes = [exe] }
        guard panel.runModal() == .OK, let executable = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = "Remove SteamStub from \(executable.lastPathComponent)?"
        alert.informativeText = "Steamless will replace this Windows executable and keep the original beside it as .steamless.bak. "
            + "Steam may restore the original when the game updates."
        alert.addButton(withTitle: "Run Steamless")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        patchButton.isEnabled = false
        spinner.startAnimation(nil)
        statusLabel.stringValue = "Preparing Steamless…"
        Task { [weak self] in
            do {
                let result = try await SteamlessService.removeSteamStub(from: executable) { [weak self] step in
                    DispatchQueue.main.async { self?.statusLabel.stringValue = step }
                }
                self?.statusLabel.stringValue = "SteamStub removed. Backup: \(result.backup.lastPathComponent)"
            } catch {
                self?.statusLabel.stringValue = "Steamless did not change the executable."
                presentAlert("Steamless failed", error.localizedDescription, style: .warning)
            }
            self?.spinner.stopAnimation(nil)
            self?.patchButton.isEnabled = true
        }
    }
}
