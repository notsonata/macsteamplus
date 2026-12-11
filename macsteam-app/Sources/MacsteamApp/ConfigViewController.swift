// Mac-friendly editor for config.yaml.

import AppKit
import Combine

final class ConfigViewController: NSViewController {
    let store: ConfigStore

    private var detailContainer: NSView!
    private var currentSection: Section = .settings

    var hideWhatsNewSwitch: NSSwitch!
    private var checkUpdateButton: NSButton?
    private var autoUpdateSwitch: NSSwitch?
    private var exportLogsButton: NSButton?
    private var exportSpinner: NSProgressIndicator?
    private var isExportingLogs = false
    private var updaterSub: AnyCancellable?

    private var appsCardList: AppCardListView?

    /// Switches the sidebar to Steam Setup (the Play alert offers it).
    var onOpenSteamSetup: (() -> Void)?

    enum Section: String, CaseIterable {
        case settings = "macSteam Settings"
        case apps = "Apps"

        var symbol: String {
            switch self {
            case .settings:  return "gearshape"
            case .apps:      return "app.badge"
            }
        }

        var title: String { rawValue }
    }

    init(store: ConfigStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 520))
        root.translatesAutoresizingMaskIntoConstraints = false
        detailContainer = root
        view = root
        showDetail(for: currentSection)
    }

    func select(section: Section) {
        _ = view   // force loadView() if the pane has never been shown
        showDetail(for: section)
    }

    func reloadFromStore() {
        if isViewLoaded {
            showDetail(for: currentSection)
        }
    }

    private func persisting(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            NSSound.beep()
            presentAlert("Couldn’t save config", error.localizedDescription, style: .warning)
        }
    }

    private func confirmDestructive(_ message: String, informative: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informative
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")     // .alertFirstButtonReturn
        alert.addButton(withTitle: "Cancel")     // .alertSecondButtonReturn
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Detail routing

    private func showDetail(for section: Section) {
        currentSection = section

        detailContainer.subviews.forEach { $0.removeFromSuperview() }

        let content: NSView
        switch section {
        case .settings:  content = buildSettingsDetail()
        case .apps:      content = buildAppsDetail()
        }
        content.translatesAutoresizingMaskIntoConstraints = false

        detailContainer.addSubview(content)
        // Settings and Apps are page scrolls with their own margins, like Trending.
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            content.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
        ])
    }

    private func buildSettingsDetail() -> NSView {
        hideWhatsNewSwitch = NSSwitch()
        hideWhatsNewSwitch.state = store.config.hideWhatsNew ? .on : .off
        hideWhatsNewSwitch.target = self
        hideWhatsNewSwitch.action = #selector(settingsChanged)
        hideWhatsNewSwitch.setAccessibilityLabel("Hide What's New shelf")

        let togglesCard = SettingsCard(rows: [
            SettingRow(title: "Hide What's New shelf",
                       subtitle: "Hides Steam's What's New shelf (news and promotions) at the top of your Steam library. Applies after Steam restarts.",
                       control: hideWhatsNewSwitch),
        ])
        let generalGroup = makeSettingsGroup(caption: "General", card: togglesCard)

        // Updates section
        let updater = UpdaterManager.shared

        let btn = NSButton(title: "Check for Updates…", target: self,
                           action: #selector(checkForUpdatesTapped))
        btn.bezelStyle = .rounded
        btn.controlSize = .regular
        btn.isEnabled = updater.canCheckForUpdates
        checkUpdateButton = btn

        let autoSwitch = NSSwitch()
        autoSwitch.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoSwitch.target = self
        autoSwitch.action = #selector(autoUpdateChanged)
        autoSwitch.setAccessibilityLabel("Automatically check for updates")
        autoUpdateSwitch = autoSwitch

        let updatesCard = SettingsCard(rows: [
            SettingRow(title: "Automatically check for updates",
                       subtitle: "macSteam+ looks for a new version in the background and offers to install it.",
                       control: autoSwitch),
            SettingRow(title: "Check for Updates",
                       subtitle: "Look for a new version of macSteam+ right now.",
                       control: btn),
        ])
        let updatesGroup = makeSettingsGroup(caption: "Updates", card: updatesCard)

        updaterSub = updater.$canCheckForUpdates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] can in self?.checkUpdateButton?.isEnabled = can }

        let accountSection = LuaToolsAccountSection()

        return makeSettingsPage(sections: [generalGroup, accountSection, updatesGroup,
                                           buildTroubleshootingGroup()])
    }

    private func buildTroubleshootingGroup() -> NSStackView {
        let button = NSButton(title: "Export Logs…", target: self, action: #selector(exportLogsTapped))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        exportLogsButton = button

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        exportSpinner = spinner

        let control = NSStackView(views: [spinner, button])
        control.orientation = .horizontal
        control.spacing = 8
        control.alignment = .centerY
        control.setAccessibilityLabel("Export logs")

        let card = SettingsCard(rows: [
            SettingRow(title: "Export logs",
                       subtitle: "Saves macSteam+, Steam and NotProton logs to a .zip you can attach to a bug report.",
                       control: control),
        ])

        let note = NSTextField(wrappingLabelWithString:
            "Logs can include your Steam account name and folder paths. Your game list and keys aren’t included.")
        note.font = Typography.caption
        note.textColor = Colors.quiet
        note.isSelectable = false
        let footnote = makeSettingsFootnote(note)

        applyExportState()
        return makeSettingsGroup(caption: "Troubleshooting", card: card, footers: [footnote])
    }

    private func applyExportState() {
        exportLogsButton?.isEnabled = !isExportingLogs
        exportLogsButton?.title = isExportingLogs ? "Exporting…" : "Export Logs…"
        if isExportingLogs { exportSpinner?.startAnimation(nil) } else { exportSpinner?.stopAnimation(nil) }
    }

    @objc private func exportLogsTapped() {
        guard !isExportingLogs else { return }
        let panel = NSSavePanel()
        panel.title = "Export Logs"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = LogExporter.defaultFileName()
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true

        let begin: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.runLogExport(to: url)
        }
        if let window = view.window {
            panel.beginSheetModal(for: window, completionHandler: begin)
        } else {
            begin(panel.runModal())
        }
    }

    private func runLogExport(to url: URL) {
        isExportingLogs = true
        applyExportState()
        let roots = LogExporter.Roots.live()
        Task { [weak self] in
            let outcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try LogExporter.export(to: url, roots: roots, facts: .live())
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            self?.finishLogExport(outcome, url: url)
        }
    }

    private func finishLogExport(_ outcome: Result<Void, Error>, url: URL) {
        isExportingLogs = false
        applyExportState()
        switch outcome {
        case .success:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .failure(let error):
            presentAlert("Couldn’t export logs", error.localizedDescription, style: .warning)
        }
    }

    @objc private func settingsChanged() {
        persisting { try store.setHideWhatsNew(hideWhatsNewSwitch.state == .on) }
    }

    @objc private func checkForUpdatesTapped() {
        UpdaterManager.shared.checkForUpdates()
    }

    @objc private func autoUpdateChanged() {
        UpdaterManager.shared.automaticallyChecksForUpdates = (autoUpdateSwitch?.state == .on)
    }

    // MARK: Apps detail (Steam game cards)

    private func buildAppsDetail() -> NSView {
        // Kept between visits so the art and names don't reload each time.
        if let list = appsCardList {
            list.refresh()
            return list
        }
        let list = AppCardListView(store: store)
        list.onOpenSteamSetup = { [weak self] in self?.onOpenSteamSetup?() }
        list.performRemoval = { [weak self] ids in
            guard let self else { return false }
            var ok = true
            self.persisting {
                do { try self.store.removeApps(ids) }
                catch { ok = false; throw error }
            }
            return ok
        }
        list.confirmRemoval = { [weak self, weak list] removed in
            guard let self, let list else { return true }
            let baseGames = removed.filter { list.dlcCount(for: $0) > 0 }
            if let game = baseGames.first, removed.count > 1 {
                let n = list.dlcCount(for: game)
                return self.confirmDestructive(
                    "Remove \(list.displayName(for: game)) and its \(n) DLC?",
                    informative: "This removes the game and its DLC from the macSteam "
                        + "configuration. macSteam will no longer unlock the title.")
            }
            if removed.count > 3 {
                return self.confirmDestructive(
                    "Remove \(removed.count) titles?",
                    informative: "This removes \(removed.count) titles from the macSteam "
                        + "configuration. macSteam will no longer unlock them.")
            }
            let names = ListFormatter.localizedString(
                byJoining: removed.map { list.displayName(for: $0) })
            let titleNoun = removed.count > 1 ? "these titles" : "the title"
            return self.confirmDestructive(
                "Remove \(names)?",
                informative: "This removes \(names) from the macSteam configuration. "
                    + "macSteam will no longer unlock \(titleNoun).")
        }
        appsCardList = list
        return list
    }

}
