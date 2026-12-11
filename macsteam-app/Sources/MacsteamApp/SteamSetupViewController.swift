// Steam Setup pane: install, update, repair and uninstall macSteam+ on one page.
//
// One status card at the top (what is installed, and the main action), one shared
// activity area for whichever action is running, and the less common actions
// (update blocking, repair, uninstall) in a separate card below.
import AppKit

final class SteamSetupViewController: NSViewController {

    // MARK: - What can run

    private enum Activity {
        case install
        case uninstall
        case repair
        case updateBlock(enabling: Bool)

        var runningTitle: String {
            switch self {
            case .install: return "Installing macSteam+"
            case .uninstall: return "Uninstalling macSteam+"
            case .repair: return "Repairing Steam"
            case .updateBlock(let enabling):
                return enabling ? "Blocking Steam updates" : "Allowing Steam updates"
            }
        }

        var successTitle: String {
            switch self {
            case .install: return "macSteam+ installed"
            case .uninstall: return "macSteam+ uninstalled"
            case .repair: return "Steam repaired"
            case .updateBlock(let enabling):
                return enabling ? "Steam updates blocked" : "Steam updates allowed"
            }
        }

        var failureTitle: String {
            switch self {
            case .repair: return "Couldn't repair"
            default: return "Couldn't complete"
            }
        }

        var successDetail: String? {
            switch self {
            case .repair:
                return "Steam has been restored to an unmodified client. "
                    + "Run Install to patch Steam with macSteam."
            default:
                return nil
            }
        }
    }

    // MARK: - Views

    private var statusGlyph: NSImageView!
    private var headlineLabel: NSTextField!
    private var detailLabel: NSTextField!
    private var primaryButton: NSButton!
    private var openButton: NSButton!

    private var steamValue: FactValue!
    private var buildValue: FactValue!
    private var dylibValue: FactValue!
    private var notProtonValue: FactValue!

    private var updateBlockValue: NSTextField!
    private var updateBlockButton: NSButton!
    private var repairButton: NSButton!
    private var uninstallButton: NSButton!

    private var activityGroup: NSStackView!
    private var activitySpinner: NSProgressIndicator!
    private var activityGlyph: NSImageView!
    private var activityTitle: NSTextField!
    private var activityDetail: NSTextField!
    private var logView: NSTextView!

    // MARK: - State

    private var isBusy = false
    private var runningActivity: Activity?
    private var logLines: [String] = []

    private var bundledDylib: URL? {
        Bundle.main.url(forResource: "macsteam", withExtension: "dylib")
    }

    // MARK: - View

    override func loadView() {
        let statusCard = buildStatusCard()
        let activity = buildActivityGroup()
        let maintenance = buildMaintenanceGroup()

        // Activity goes last: it only appears once an action runs.
        let scroll = makeSettingsPage(sections: [statusCard, maintenance, activity])

        view = scroll
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
    }

    // MARK: Status card

    private func buildStatusCard() -> NSView {
        statusGlyph = NSImageView()
        statusGlyph.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        statusGlyph.setAccessibilityElement(false)   // the headline carries the meaning
        statusGlyph.translatesAutoresizingMaskIntoConstraints = false

        headlineLabel = NSTextField(labelWithString: "")
        headlineLabel.font = .systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
        headlineLabel.textColor = .labelColor
        headlineLabel.lineBreakMode = .byWordWrapping
        headlineLabel.maximumNumberOfLines = 0

        detailLabel = NSTextField(labelWithString: "")
        detailLabel.font = Typography.body
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0

        primaryButton = makeButton(title: "Install", target: self, action: #selector(doInstall))
        primaryButton.keyEquivalent = "\r"
        primaryButton.controlSize = .large
        openButton = makeButton(title: "Open Steam", target: self, action: #selector(openSteam))
        openButton.controlSize = .large

        let text = NSStackView(views: [headlineLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.translatesAutoresizingMaskIntoConstraints = false

        let buttons = NSStackView(views: [primaryButton, openButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(statusGlyph)
        header.addSubview(text)
        header.addSubview(buttons)

        let inset = SettingsCard.hInset
        NSLayoutConstraint.activate([
            statusGlyph.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: inset),
            statusGlyph.topAnchor.constraint(equalTo: header.topAnchor, constant: 18),
            statusGlyph.widthAnchor.constraint(equalToConstant: 34),
            statusGlyph.heightAnchor.constraint(equalToConstant: 34),

            text.leadingAnchor.constraint(equalTo: statusGlyph.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -inset),
            text.topAnchor.constraint(equalTo: header.topAnchor, constant: 18),

            buttons.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            buttons.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 16),
            buttons.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -18),
        ])

        let steamRow: SettingRow
        let buildRow: SettingRow
        let dylibRow: SettingRow
        let notProtonRow: SettingRow
        (steamRow, steamValue) = makeFactRow(title: "Steam.app")
        (buildRow, buildValue) = makeFactRow(title: "Steam build")
        (dylibRow, dylibValue) = makeFactRow(title: "macSteam+ dylib")
        (notProtonRow, notProtonValue) = makeFactRow(title: "NotProton compatibility")

        return SettingsCard(rows: [header, steamRow, buildRow, dylibRow, notProtonRow])
    }

    private struct FactValue {
        let dot: NSImageView
        let label: NSTextField

        @MainActor
        func set(_ text: String, tone: StatusTone) {
            label.stringValue = text
            dot.contentTintColor = tone.color
        }
    }

    private func makeFactRow(title: String) -> (SettingRow, FactValue) {
        let dot = NSImageView()
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = .init(pointSize: 8, weight: .regular)
        dot.setAccessibilityElement(false)
        dot.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "")
        label.font = Typography.body
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [dot, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        let row = SettingRow(title: title, control: stack)
        return (row, FactValue(dot: dot, label: label))
    }

    // MARK: Activity

    private func buildActivityGroup() -> NSStackView {
        activitySpinner = NSProgressIndicator()
        activitySpinner.style = .spinning
        activitySpinner.controlSize = .small
        activitySpinner.isDisplayedWhenStopped = false
        activitySpinner.translatesAutoresizingMaskIntoConstraints = false

        activityGlyph = NSImageView()
        activityGlyph.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        activityGlyph.setAccessibilityElement(false)
        activityGlyph.translatesAutoresizingMaskIntoConstraints = false

        activityTitle = NSTextField(labelWithString: "")
        activityTitle.font = Typography.sectionHeader
        activityTitle.textColor = .labelColor
        activityTitle.lineBreakMode = .byTruncatingTail
        activityTitle.translatesAutoresizingMaskIntoConstraints = false

        activityDetail = NSTextField(labelWithString: "")
        activityDetail.font = Typography.caption
        activityDetail.textColor = .secondaryLabelColor
        activityDetail.lineBreakMode = .byWordWrapping
        activityDetail.maximumNumberOfLines = 0
        activityDetail.isHidden = true
        activityDetail.translatesAutoresizingMaskIntoConstraints = false

        logView = NSTextView()
        logView.isEditable = false
        logView.isSelectable = true
        logView.drawsBackground = false
        logView.isRichText = false
        logView.textContainerInset = NSSize(width: 0, height: 2)
        logView.isVerticallyResizable = true
        logView.isHorizontallyResizable = false
        logView.autoresizingMask = [.width]
        logView.textContainer?.widthTracksTextView = true
        logView.setAccessibilityLabel("Activity log")

        let logScroll = makeScrollView()
        logScroll.documentView = logView
        logScroll.translatesAutoresizingMaskIntoConstraints = false

        let card = SoftCardView()
        card.addSubview(activitySpinner)
        card.addSubview(activityGlyph)
        card.addSubview(activityTitle)
        card.addSubview(activityDetail)
        card.addSubview(logScroll)

        let inset = SettingsCard.hInset
        NSLayoutConstraint.activate([
            activityGlyph.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
            activityGlyph.centerYAnchor.constraint(equalTo: activityTitle.centerYAnchor),
            activityGlyph.widthAnchor.constraint(equalToConstant: 18),
            activitySpinner.centerXAnchor.constraint(equalTo: activityGlyph.centerXAnchor),
            activitySpinner.centerYAnchor.constraint(equalTo: activityGlyph.centerYAnchor),

            activityTitle.leadingAnchor.constraint(equalTo: activityGlyph.trailingAnchor, constant: 8),
            activityTitle.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
            activityTitle.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),

            activityDetail.leadingAnchor.constraint(equalTo: activityTitle.leadingAnchor),
            activityDetail.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
            activityDetail.topAnchor.constraint(equalTo: activityTitle.bottomAnchor, constant: 2),

            logScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
            logScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
            logScroll.topAnchor.constraint(equalTo: activityDetail.bottomAnchor, constant: 8),
            logScroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            logScroll.heightAnchor.constraint(equalToConstant: 110),
        ])

        let group = NSStackView(views: [settingsGroupLabel("Activity"), card])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 8
        group.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        group.isHidden = true   // shown once an action has run
        activityGroup = group
        return group
    }

    // MARK: Maintenance

    private func buildMaintenanceGroup() -> NSStackView {
        updateBlockValue = NSTextField(labelWithString: "")
        updateBlockValue.font = Typography.body
        updateBlockValue.textColor = .secondaryLabelColor
        updateBlockButton = makeButton(title: "Allow Updates", target: self, action: #selector(toggleUpdateBlock))
        let updateControl = NSStackView(views: [updateBlockValue, updateBlockButton])
        updateControl.orientation = .horizontal
        updateControl.alignment = .centerY
        updateControl.spacing = 12

        repairButton = makeButton(title: "Repair\u{2026}", target: self, action: #selector(doRepair))
        uninstallButton = makeButton(title: "Uninstall\u{2026}", target: self, action: #selector(doUninstall))
        uninstallButton.hasDestructiveAction = true

        let card = SettingsCard(rows: [
            SettingRow(title: "Steam updates",
                       subtitle: "macSteam+ stops Steam from updating its own client. "
                           + "Allowing updates can break macSteam+ until it is updated to match.",
                       control: updateControl),
            SettingRow(title: "Repair Steam",
                       subtitle: "Removes macSteam+ and downloads a clean copy of Steam at the latest "
                           + "supported build. This can take a few minutes.",
                       control: repairButton),
            SettingRow(title: "Uninstall macSteam+",
                       subtitle: "Downloads a clean, Valve-signed Steam and replaces the installed one, "
                           + "removing macSteam+ completely. Takes a few minutes.",
                       control: uninstallButton),
        ])

        let group = makeSettingsGroup(caption: "Maintenance", card: card)
        return group
    }

    // MARK: - Status rendering

    private func refresh() {
        guard !isBusy else { return }

        let status = SteamInstaller.status()
        let blockOn = SteamInstaller.updateBlockEnabled()
        let steamPresent = status != .steamMissing
        let repairable = MacCrab.status() != .steamMissing

        // Header.
        var summary = summarize(status: status, blockOn: blockOn)
        if bundledDylib == nil && steamPresent {
            let note = "This copy of the app doesn't include the macSteam+ payload, so it can't install."
            summary = Summary(tone: summary.tone, headline: summary.headline,
                              detail: summary.detail.isEmpty ? note : summary.detail + "\n" + note)
        }
        statusGlyph.image = NSImage(systemSymbolName: summary.tone.symbol, accessibilityDescription: nil)
        statusGlyph.contentTintColor = summary.tone.color
        headlineLabel.stringValue = summary.headline
        detailLabel.stringValue = summary.detail
        detailLabel.isHidden = summary.detail.isEmpty

        // Facts.
        renderFacts(status: status)

        // Primary action.
        switch status {
        case .installed: primaryButton.title = "Reinstall"
        case .outdated: primaryButton.title = "Update"
        default: primaryButton.title = "Install"
        }
        primaryButton.isEnabled = bundledDylib != nil && steamPresent
        openButton.isEnabled = steamPresent

        // Maintenance.
        updateBlockValue.stringValue = blockOn ? "Blocked" : "Allowed"
        updateBlockButton.title = blockOn ? "Allow Updates" : "Block Updates"
        switch status {
        case .installed, .outdated: updateBlockButton.isEnabled = true
        default: updateBlockButton.isEnabled = false
        }
        repairButton.isEnabled = repairable
        switch status {
        case .installed, .outdated: uninstallButton.isEnabled = true
        case .notInstalled, .steamMissing, .foreign: uninstallButton.isEnabled = false
        }
    }

    private func renderFacts(status: SteamInstaller.Status) {
        let steamPresent = status != .steamMissing
        steamValue.set(steamPresent ? "Found" : "Not found", tone: steamPresent ? .ok : .bad)

        switch MacCrab.status() {
        case .supported:
            buildValue.set(MacCrab.detectedVersion().map { "\($0) \u{00B7} supported" } ?? "Supported",
                           tone: .ok)
        case .unsupported(let version):
            buildValue.set("\(version) \u{00B7} not the supported build", tone: .warn)
        case .unknown:
            buildValue.set("Unreadable", tone: .warn)
        case .steamMissing:
            buildValue.set(steamPresent ? "Not unpacked yet" : "\u{2014}", tone: .neutral)
        }

        switch status {
        case .installed:
            if let deployed = SteamInstaller.deployedDylibVersion() {
                dylibValue.set("v\(deployed) \u{00B7} up to date", tone: .ok)
            } else {
                dylibValue.set("Installed \u{00B7} up to date", tone: .ok)
            }
        case .outdated(let bundled, let deployed):
            dylibValue.set("v\(deployed) \u{00B7} update to v\(bundled) available", tone: .warn)
        case .notInstalled:
            dylibValue.set("Not installed", tone: .neutral)
        case .foreign:
            dylibValue.set("Patched by another tool", tone: .warn)
        case .steamMissing:
            dylibValue.set("\u{2014}", tone: .neutral)
        }

        switch NotProtonStatus.current() {
        case .notInstalled:
            notProtonValue.set("Not installed", tone: .neutral)
        case .incomplete(let reason):
            notProtonValue.set("Needs repair \u{00B7} \(reason)", tone: .warn)
        case .installed(let version):
            notProtonValue.set(version.map { "v\($0) \u{00B7} installed" } ?? "Installed", tone: .ok)
        }
    }

    private struct Summary {
        let tone: StatusTone
        let headline: String
        let detail: String
    }

    private func summarize(status: SteamInstaller.Status, blockOn: Bool) -> Summary {
        switch status {
        case .steamMissing:
            return Summary(tone: .bad, headline: "Steam not found",
                           detail: "Steam isn't in your Applications folder. Install it from Valve, then come back.")
        case .installed:
            return blockOn
                ? Summary(tone: .ok, headline: "Installed", detail: "")
                : Summary(tone: .warn, headline: "Installed, updates allowed",
                          detail: "Steam can update its client. A future update will break macSteam until macSteam is updated to match.")
        case .outdated(let bundled, let deployed):
            return Summary(tone: .warn, headline: "Update available",
                           detail: "A newer dylib is bundled (v\(bundled)). The installed version is v\(deployed). Click Update to apply it.")
        case .notInstalled, .foreign:
            return Summary(tone: .ok, headline: "Ready to install",
                           detail: "Steam is present. Click Install to patch it.")
        }
    }

    private func buildIsOlder(_ lhs: String, than rhs: String) -> Bool {
        guard let l = Int(lhs), let r = Int(rhs) else { return false }
        return l < r
    }

    // MARK: - Running an action

    private func setControlsEnabled(_ enabled: Bool) {
        for button in [primaryButton, openButton, updateBlockButton, repairButton, uninstallButton] {
            button?.isEnabled = enabled
        }
    }

    /// Runs `work` off the main thread with all actions disabled, streaming its
    /// steps to the shared activity area. Failures keep the app's existing alerts.
    private func run(_ activity: Activity,
                     work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> Void) {
        isBusy = true
        runningActivity = activity
        logLines = []
        renderLog()
        setControlsEnabled(false)

        statusGlyph.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                                    accessibilityDescription: nil)
        statusGlyph.contentTintColor = .secondaryLabelColor
        headlineLabel.stringValue = "\(activity.runningTitle)\u{2026}"
        detailLabel.stringValue = ""
        detailLabel.isHidden = true

        activityGroup.isHidden = false
        // It sits below Maintenance, so bring it into view once laid out.
        DispatchQueue.main.async { [weak self] in
            guard let group = self?.activityGroup else { return }
            group.superview?.layoutSubtreeIfNeeded()
            group.scrollToVisible(group.bounds)
        }
        activityTitle.stringValue = activity.runningTitle
        activityDetail.stringValue = ""
        activityDetail.isHidden = true
        activityGlyph.isHidden = true
        activitySpinner.startAnimation(nil)

        let step: @Sendable (String) -> Void = { [weak self] message in
            DispatchQueue.main.async { self?.appendStep(message) }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<Void, Error> = Result { try work(step) }
            DispatchQueue.main.async {
                self?.finish(activity, result: result)
            }
        }
    }

    private func appendStep(_ message: String) {
        guard isBusy else { return }
        // Download progress arrives as "Downloaded n/total"; keep one updating line.
        if message.hasPrefix("Downloaded "), logLines.last?.hasPrefix("Downloaded ") == true {
            logLines[logLines.count - 1] = message
        } else {
            logLines.append(message)
        }
        detailLabel.stringValue = message
        detailLabel.isHidden = false
        renderLog()
    }

    private func finish(_ activity: Activity, result: Result<Void, Error>) {
        isBusy = false
        runningActivity = nil
        activitySpinner.stopAnimation(nil)
        activityGlyph.isHidden = false

        switch result {
        case .success:
            activityGlyph.image = NSImage(systemSymbolName: StatusTone.ok.symbol, accessibilityDescription: nil)
            activityGlyph.contentTintColor = StatusTone.ok.color
            activityTitle.stringValue = activity.successTitle
            if let detail = activity.successDetail {
                activityDetail.stringValue = detail
                activityDetail.isHidden = false
            }
            refresh()
        case .failure(let error):
            activityGlyph.image = NSImage(systemSymbolName: StatusTone.bad.symbol, accessibilityDescription: nil)
            activityGlyph.contentTintColor = StatusTone.bad.color
            activityTitle.stringValue = activity.failureTitle
            activityDetail.stringValue = error is SteamInstaller.PermissionDenied
                ? "macSteam+ needs permission to modify apps."
                : error.localizedDescription
            activityDetail.isHidden = false
            refresh()
            if error is SteamInstaller.PermissionDenied {
                presentAppManagementAlert()
            } else {
                presentAlert(activity.failureTitle, error.localizedDescription, style: .warning)
            }
        }
    }

    private func renderLog() {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let text = NSMutableAttributedString()
        for (index, line) in logLines.enumerated() {
            let isLast = index == logLines.count - 1
            text.append(NSAttributedString(
                string: line + (isLast ? "" : "\n"),
                attributes: [.font: font,
                             .foregroundColor: isLast ? NSColor.labelColor : NSColor.secondaryLabelColor]))
        }
        logView.textStorage?.setAttributedString(text)
        logView.scrollToEndOfDocument(nil)
    }

    // MARK: - Actions

    @objc private func doInstall() {
        guard let dylib = bundledDylib else { return }

        switch MacCrab.status() {
        case .unsupported(let version):
            promptVersionFix(currentBuild: version, dylib: dylib)
        default:
            runInstall(dylib: dylib, pinFirst: false)
        }
    }

    private func promptVersionFix(currentBuild: String, dylib: URL) {
        let tooOld = buildIsOlder(currentBuild, than: MacCrab.supportedVersion)
        let alert = NSAlert()
        alert.alertStyle = .warning
        if tooOld {
            alert.messageText = "Steam version is older than the supported version"
            alert.informativeText = "Your Steam client is on a build of Steam that is older "
                + "than the build that macSteam supports. This installer can upgrade you to the "
                + "latest supported version of Steam, or you can install on your current "
                + "build\u{2026}at your own risk."
            alert.addButton(withTitle: "Update and Install")
        } else {
            alert.messageText = "Steam version is newer than the supported version!"
            alert.informativeText = "Your Steam client is on a build of Steam that is newer "
                + "than the build that macSteam supports! This installer can downgrade you to "
                + "the latest supported version of Steam, or you can install anyway on your "
                + "current build\u{2026}at your own risk."
            alert.addButton(withTitle: "Downgrade and Install")
        }
        alert.addButton(withTitle: "Install Anyway")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:  runInstall(dylib: dylib, pinFirst: true)
        case .alertSecondButtonReturn: runInstall(dylib: dylib, pinFirst: false)
        default: return
        }
    }

    private func runInstall(dylib: URL, pinFirst: Bool) {
        run(.install) { step in
            switch SteamInstaller.status() {
            case .installed, .outdated:
                step("Copying macSteam+ into Steam and signing it")
                try SteamInstaller.install(sourceDylib: dylib)
            default:
                try MacCrab.ensurePristineBundle(progress: step)
                if pinFirst { try MacCrab.pinToSupported(progress: step) }
                step("Copying macSteam+ into Steam and signing it")
                try SteamInstaller.install(sourceDylib: dylib)
            }
            step("Done")
        }
    }

    @objc private func doUninstall() {
        switch SteamInstaller.status() {
        case .installed, .outdated: break
        default: return
        }
        let alert = NSAlert()
        alert.messageText = "Uninstall macSteam from Steam?"
        alert.informativeText = "This downloads a clean, Valve-signed Steam and replaces the "
            + "installed one, removing macSteam completely. Takes a few minutes."
            + (SteamInstaller.hasOtherInsertedLibraries()
               ? " Other tools injected into Steam, such as NotProton, will also need to be reinstalled."
               : "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(.uninstall) { step in
            try MacCrab.uninstallToStock(progress: step)
        }
    }

    @objc private func doRepair() {
        let alert = NSAlert()
        alert.messageText = "Reinstall Steam at the latest build?"
        alert.informativeText = "This will remove macSteam and download a clean copy of Steam. "
            + "This can take a few minutes."
            + (SteamInstaller.hasOtherInsertedLibraries()
               ? " Other tools injected into Steam, such as NotProton, will also need to be reinstalled."
               : "")
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Repair")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(.repair) { step in
            step("Getting ready to repair Steam")
            try MacCrab.repairToStock(progress: step)
        }
    }

    @objc private func toggleUpdateBlock() {
        guard SteamInstaller.updateBlockEnabled() else {
            run(.updateBlock(enabling: true)) { step in
                step("Writing steam.cfg")
                try SteamInstaller.enableUpdateBlock()
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Allow Steam to update?"
        alert.informativeText = "macSteam blocks the Steam client from updating the client "
            + "itself. If you disable this behavior, a future Steam update will break macSteam "
            + "until macSteam is updated to match. You have been warned."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(.updateBlock(enabling: false)) { step in
            step("Removing steam.cfg")
            try SteamInstaller.disableUpdateBlock()
        }
    }

    @objc private func openSteam() {
        NSWorkspace.shared.open(Paths.steamApp)
    }
}
