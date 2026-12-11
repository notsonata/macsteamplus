// Main split view controller
import AppKit

final class MainViewController: NSSplitViewController {
    let store: ConfigStore

    private var sidebarVC: SidebarViewController!
    private var detailContainerVC: NSViewController!
    private var importVC: ImportViewController!
    private var configVC: ConfigViewController!
    private var steamSetupVC: SteamSetupViewController!
    private var windowsToolsVC: WindowsToolsViewController!

    enum Item: Equatable {
        case steamSetup
        case importZip
        case windowsTools
        case config(ConfigViewController.Section)
    }

    private var activeItem: Item?

    init(store: ConfigStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        importVC = ImportViewController(store: store, onConfigChanged: { [weak self] in
            self?.configVC.reloadFromStore()
        })
        importVC.onShowInApps = { [weak self] in self?.sidebarVC.select(.config(.apps)) }
        configVC = ConfigViewController(store: store)
        // The Play alert on the Apps page can send the user to Steam Setup.
        configVC.onOpenSteamSetup = { [weak self] in self?.sidebarVC.select(.steamSetup) }
        steamSetupVC = SteamSetupViewController()
        windowsToolsVC = WindowsToolsViewController()

        detailContainerVC = NSViewController()
        detailContainerVC.view = NSView()
        detailContainerVC.addChild(steamSetupVC)
        detailContainerVC.addChild(importVC)
        detailContainerVC.addChild(configVC)
        detailContainerVC.addChild(windowsToolsVC)

        sidebarVC = SidebarViewController(onSelect: { [weak self] item in
            self?.show(item)
        })

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 240
        sidebarItem.canCollapse = false

        let detailItem = NSSplitViewItem(viewController: detailContainerVC)
        detailItem.minimumThickness = 420

        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)

        super.loadView()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.delegate = self
        sidebarVC.selectDefault()
    }

    // MARK: - Detail routing

    private func show(_ item: Item) {
        activeItem = item
        let child: NSViewController
        let title: String
        switch item {
        case .steamSetup:
            child = steamSetupVC
            title = "Steam Setup"
        case .importZip:
            child = importVC
            title = "Import Apps"
        case .windowsTools:
            child = windowsToolsVC
            title = "Windows Game Tools"
        case .config(let section):
            configVC.select(section: section)
            child = configVC
            title = section.title
        }
        // Native window title: the toolbar lays it out (Liquid Glass style).
        view.window?.title = title
        swapDetail(to: child.view)
    }

    private func swapDetail(to newView: NSView) {
        let host = detailContainerVC.view
        guard newView.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        newView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(newView)
        // The window uses a full-size content view, so the toolbar overlaps the
        // top of the detail area; start the pane below it.
        NSLayoutConstraint.activate([
            newView.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
            newView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            newView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            newView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    // MARK: - Menu / toolbar actions (routed via first responder / nil target)

    @objc func importZip() {
        sidebarVC.select(.importZip)
        importVC.pickZip()
    }
}

// MARK: - Window

extension MainViewController: NSWindowDelegate {
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        activeItem == .importZip ? importVC.reviewUndoManager : nil
    }
}

// MARK: - Toolbar

extension MainViewController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        nil
    }
}

