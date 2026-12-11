// Store preview of one game: header art, title, credits, price and score badges,
// genre and tag pills, the description with Read More, and a screenshot grid.
// The art and screenshots open in the image viewer. Used by the Import search
// panel and Trending.
import AppKit

@MainActor
final class GamePreviewView: NSView {
    private static let headerWidth: CGFloat = 248
    private static let headerHeight: CGFloat = (248 * 215.0 / 460.0).rounded()
    private static let shotColumns = 3
    private static let shotsPerStep = 6
    private static let inset: CGFloat = 16

    private let headerTile = ImageTileButton(label: "Header art, view larger", glyphName: "gamecontroller")
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private var storeButton: NSButton!
    private let credits = NSGridView()
    private let developerValue = NSTextField(labelWithString: "")
    private let publisherValue = NSTextField(labelWithString: "")
    private let releaseKey = NSTextField(labelWithString: "Release Date")
    private let releaseValue = NSTextField(labelWithString: "")
    private let badges = FlowLayoutView()
    private let appIDLabel = NSTextField(labelWithString: "")
    private let pills = FlowLayoutView()
    private let drmNotice = DRMNoticeView()
    private var top: NSStackView!
    private static let stackBelow: CGFloat = 600

    private let descriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let aboutLabel = NSTextField(wrappingLabelWithString: "")
    private var readMoreButton: NSButton!

    private let shotsCaption = NSTextField(labelWithString: "Screenshots")
    private let shotsGrid = AdaptiveGridView()
    private var showMoreButton: NSButton!

    /// Called when the store details arrive, after the preview has painted them.
    var onDetailsLoaded: ((StoreAppDetails) -> Void)?

    private(set) var appID: Int?
    private var details: StoreAppDetails?
    private var tags: [String] = []
    private var expanded = false
    private var shownShots = 0

    // The details load, the tags load and their image loads. A new load or
    // cancel() stops them, so a late reply never paints another game's data.
    private var loadTask: Task<Void, Never>?
    private var tagsTask: Task<Void, Never>?
    private var imageTasks: [Task<Void, Never>] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        applyCardSurface()
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
    }

    // MARK: - Build

    private func build() {
        headerTile.cornerRadius = 8
        headerTile.onPress = { [weak self] in self?.openViewer(at: 0) }
        NSLayoutConstraint.activate([
            headerTile.widthAnchor.constraint(equalToConstant: Self.headerWidth),
            headerTile.heightAnchor.constraint(equalToConstant: Self.headerHeight),
        ])

        nameLabel.font = .systemFont(ofSize: 20, weight: .bold)
        nameLabel.textColor = .labelColor
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isSelectable = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Loading store details")

        storeButton = NSButton(title: "View on Steam", target: self, action: #selector(openStorePage))
        storeButton.isBordered = false
        storeButton.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
        storeButton.imagePosition = .imageTrailing
        storeButton.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        storeButton.font = .systemFont(ofSize: 12, weight: .medium)
        storeButton.contentTintColor = .linkColor
        storeButton.attributedTitle = NSAttributedString(string: "View on Steam", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.linkColor,
        ])
        storeButton.setContentHuggingPriority(.required, for: .horizontal)
        storeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        storeButton.setAccessibilityLabel("View on Steam, opens the store page in your browser")
        storeButton.toolTip = "Open the Steam store page"

        let titleRow = NSStackView(views: [nameLabel, spinner, storeButton])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 8
        titleRow.setCustomSpacing(12, after: spinner)

        // Developer, publisher and release date as a two-column list.
        let developerKey = keyLabel("Developer")
        let publisherKey = keyLabel("Publisher")
        _ = keyLabel(releaseKey)
        for value in [developerValue, publisherValue, releaseValue] {
            value.font = .systemFont(ofSize: 13)
            value.textColor = .labelColor
            value.lineBreakMode = .byTruncatingTail
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        credits.addRow(with: [developerKey, developerValue])
        credits.addRow(with: [publisherKey, publisherValue])
        credits.addRow(with: [releaseKey, releaseValue])
        credits.rowSpacing = 4
        credits.columnSpacing = 12
        credits.rowAlignment = .firstBaseline
        credits.column(at: 0).xPlacement = .leading
        credits.translatesAutoresizingMaskIntoConstraints = false
        credits.setContentHuggingPriority(.required, for: .vertical)

        appIDLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        appIDLabel.textColor = Colors.quiet
        appIDLabel.setAccessibilityLabel("")

        badges.hSpacing = 6
        badges.vSpacing = 6
        badges.centerItemsVertically = true

        let info = NSStackView(views: [titleRow, credits, badges])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 10
        info.setCustomSpacing(12, after: credits)
        titleRow.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true
        credits.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor).isActive = true
        badges.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true
        appIDLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        info.setHuggingPriority(.init(1), for: .horizontal)
        top = NSStackView(views: [headerTile, info])
        top.orientation = .horizontal
        top.alignment = .top
        top.spacing = 16

        pills.hSpacing = 6
        pills.vSpacing = 6
        pills.setAccessibilityElement(true)
        pills.setAccessibilityRole(.list)
        pills.setAccessibilityLabel("Genres and tags")

        for label in [descriptionLabel, aboutLabel] {
            label.font = Typography.body
            label.textColor = .labelColor
            label.isSelectable = false
            label.lineBreakMode = .byWordWrapping
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        aboutLabel.isSelectable = true
        aboutLabel.isHidden = true

        readMoreButton = linkButton("Read More", #selector(toggleReadMore))
        readMoreButton.isHidden = true

        shotsCaption.font = .systemFont(ofSize: 13, weight: .semibold)
        shotsCaption.textColor = Colors.secondaryText
        shotsGrid.fixedColumns = Self.shotColumns
        shotsGrid.spacing = 8
        shotsGrid.itemHeight = { $0 * 9 / 16 }
        shotsGrid.setAccessibilityElement(true)
        shotsGrid.setAccessibilityRole(.group)
        shotsGrid.setAccessibilityLabel("Screenshots")
        showMoreButton = makeButton(title: "Show More", target: self, action: #selector(showMoreShots))
        showMoreButton.controlSize = .small

        let stack = NSStackView(views: [top, drmNotice, pills, descriptionLabel, aboutLabel, readMoreButton,
                                        shotsCaption, shotsGrid, showMoreButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(14, after: top)
        stack.setCustomSpacing(4, after: descriptionLabel)
        stack.setCustomSpacing(4, after: aboutLabel)
        stack.setCustomSpacing(16, after: readMoreButton)
        stack.setCustomSpacing(8, after: shotsCaption)
        stack.setCustomSpacing(10, after: shotsGrid)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let I = Self.inset
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: I),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: I),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -I),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -I),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor),
            drmNotice.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pills.widthAnchor.constraint(equalTo: stack.widthAnchor),
            descriptionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            aboutLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            shotsGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @discardableResult
    private func keyLabel(_ text: String) -> NSTextField {
        keyLabel(NSTextField(labelWithString: text))
    }

    @discardableResult
    private func keyLabel(_ label: NSTextField) -> NSTextField {
        label.font = .systemFont(ofSize: 12)
        label.textColor = Colors.secondaryText
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    private func linkButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.linkColor,
        ])
        return button
    }

    private func setLinkTitle(_ button: NSButton, _ title: String) {
        button.title = title
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.linkColor,
        ])
    }

    // Narrow: the art sits above the info instead of beside it.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let top else { return }
        let vertical = newSize.width < Self.stackBelow
        let orientation: NSUserInterfaceLayoutOrientation = vertical ? .vertical : .horizontal
        guard top.orientation != orientation else { return }
        top.orientation = orientation
        top.alignment = vertical ? .leading : .top
        top.spacing = vertical ? 14 : 16
        if let info = top.arrangedSubviews.last {
            infoFill?.isActive = false
            infoFill = vertical ? info.widthAnchor.constraint(equalTo: top.widthAnchor) : nil
            infoFill?.isActive = true
        }
    }
    private var infoFill: NSLayoutConstraint?

    // MARK: - Loading

    /// Shows `fallbackName` and the app ID at once, then fills in store details and tags.
    func load(appID: Int, fallbackName: String) {
        cancel()
        self.appID = appID
        details = nil
        tags = []
        expanded = false
        let shownName = fallbackName == String(appID) ? "Steam app \(appID)" : fallbackName
        nameLabel.stringValue = shownName
        credits.isHidden = true
        drmNotice.apply(nil)
        setBadges(price: nil, metacritic: nil, drm: nil, appID: appID)
        pills.setItems([])
        pills.isHidden = true
        descriptionLabel.stringValue = ""
        descriptionLabel.textColor = .labelColor
        descriptionLabel.isHidden = true
        aboutLabel.isHidden = true
        readMoreButton.isHidden = true
        headerTile.setImage(nil)
        setScreenshots([])
        spinner.isHidden = false
        spinner.startAnimation(nil)
        setAccessibilityLabel("Preview of \(shownName)")

        loadTask = Task { [weak self] in
            do {
                let details = try await SteamStoreClient.shared.details(appID: appID)
                guard let self, !Task.isCancelled, self.appID == appID else { return }
                self.apply(details)
            } catch {
                guard let self, !Task.isCancelled, self.appID == appID else { return }
                self.loadTask = nil
                self.stopSpinner()
                self.descriptionLabel.stringValue = "Store details aren’t available for this app."
                self.descriptionLabel.textColor = Colors.secondaryText
                self.descriptionLabel.isHidden = false
            }
        }
        tagsTask = Task { [weak self] in
            guard let tags = try? await SteamStoreClient.shared.tags(appID: appID) else { return }
            guard let self, !Task.isCancelled, self.appID == appID else { return }
            self.tags = tags
            self.updatePills()
        }
    }

    /// Stops the details, tags and image loads; what is already shown stays.
    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        tagsTask?.cancel()
        tagsTask = nil
        imageTasks.forEach { $0.cancel() }
        imageTasks = []
        stopSpinner()
    }

    var isLoading: Bool { loadTask != nil && spinner.isHidden == false }

    private func stopSpinner() {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
    }

    func apply(_ details: StoreAppDetails) {
        loadTask = nil
        stopSpinner()
        self.details = details
        if !details.name.isEmpty { nameLabel.stringValue = details.name }

        let developers = details.developers.prefix(3).joined(separator: ", ")
        let publishers = details.publishers.prefix(3).joined(separator: ", ")
        setCredit(row: 0, developers)
        setCredit(row: 1, publishers)
        if let date = details.releaseDate {
            releaseKey.stringValue = details.comingSoon ? "Coming" : "Release Date"
            setCredit(row: 2, date)
        } else {
            releaseKey.stringValue = "Release Date"
            setCredit(row: 2, details.comingSoon ? "Coming soon" : "")
        }
        credits.isHidden = developers.isEmpty && publishers.isEmpty && credits.row(at: 2).isHidden

        setBadges(price: details.price, metacritic: details.metacritic, drm: details.drm, appID: details.appID)
        drmNotice.apply(details.drm)
        updatePills()

        descriptionLabel.textColor = .labelColor
        descriptionLabel.stringValue = details.shortDescription
        descriptionLabel.isHidden = details.shortDescription.isEmpty
        aboutLabel.attributedStringValue = Self.aboutText(details.about)
        // Read More only when the About text says more than the summary.
        let aboutLength = details.about.reduce(0) { $0 + $1.text.count }
        readMoreButton.isHidden = details.about.isEmpty || aboutLength <= details.shortDescription.count + 40
        if details.shortDescription.isEmpty, !details.about.isEmpty {
            // No summary: the About text is all there is, so show it whole.
            aboutLabel.isHidden = false
            readMoreButton.isHidden = true
        }
        setLinkTitle(readMoreButton, "Read More")
        setAccessibilityLabel("Preview of \(nameLabel.stringValue)")

        let appID = details.appID
        if let header = details.headerURL {
            loadImage(header, width: Self.headerWidth * 2, appID: appID) { [weak self] image in
                self?.headerTile.setImage(image)
            }
        }
        setScreenshots(details.screenshots)
        onDetailsLoaded?(details)
    }

    // Read-only state for tests.
    var isDRMNoticeVisible: Bool { !drmNotice.isHidden }
    var drmNoticeAccessibilityLabel: String? { drmNotice.isHidden ? nil : drmNotice.accessibilityLabel() }
    var badgeAccessibilityLabels: [String] {
        badges.subviews.compactMap { $0.accessibilityLabel() }
    }
    var badgeViews: [NSView] { badges.subviews }

    private func setCredit(row: Int, _ value: String) {
        let field = [developerValue, publisherValue, releaseValue][row]
        field.stringValue = value
        field.toolTip = value.isEmpty ? nil : value
        credits.row(at: row).isHidden = value.isEmpty
    }

    private func setBadges(price: StorePrice?, metacritic: Int?, drm: ExternalDRM?, appID: Int) {
        var items: [NSView] = []
        if let price {
            if price.discountPercent > 0 {
                let off = PillView("−\(price.discountPercent)%", tone: .positive,
                                   font: .systemFont(ofSize: 12, weight: .bold), hPad: 7, vPad: 3)
                off.setAccessibilityLabel("\(price.discountPercent) percent off")
                items.append(off)
                if let initial = price.initial {
                    let was = NSTextField(labelWithAttributedString: NSAttributedString(string: initial, attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Colors.secondaryText,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    ]))
                    was.setAccessibilityLabel("was \(initial)")
                    items.append(was)
                }
            }
            let final = PillView(price.final, tone: .accent,
                                 font: .systemFont(ofSize: 12, weight: .semibold), hPad: 8, vPad: 3)
            final.setAccessibilityLabel("Price \(price.final)")
            items.append(final)
        }
        if let metacritic {
            let fill: NSColor = metacritic >= 75 ? .systemGreen : metacritic >= 50 ? .systemYellow : .systemRed
            let text: NSColor = metacritic >= 50 && metacritic < 75 ? .black : .white
            let score = PillView("Metacritic \(metacritic)", tone: .custom(fill.withAlphaComponent(0.9), text: text),
                                 font: .systemFont(ofSize: 12, weight: .semibold), hPad: 8, vPad: 3)
            score.setAccessibilityLabel("Metacritic score \(metacritic)")
            items.append(score)
        }
        if let drm { items.append(makeDRMPill(drm)) }
        appIDLabel.stringValue = "App \(appID)"
        appIDLabel.setAccessibilityLabel("App ID \(appID)")
        items.append(appIDLabel)
        badges.setItems(items)
    }

    // Genres first (tinted), then the user tags not already named as a genre.
    private func updatePills() {
        let genres = details?.genres ?? []
        let known = Set(genres.map { $0.lowercased() })
        let extra = tags.filter { !known.contains($0.lowercased()) }
        var views: [NSView] = genres.map { PillView($0, tone: .accent) }
        views += extra.map { PillView($0) }
        pills.setItems(views)
        pills.isHidden = views.isEmpty
    }

    // MARK: - Read More

    @objc private func toggleReadMore() {
        expanded.toggle()
        descriptionLabel.isHidden = expanded || descriptionLabel.stringValue.isEmpty
        aboutLabel.isHidden = !expanded
        setLinkTitle(readMoreButton, expanded ? "Read Less" : "Read More")
        readMoreButton.setAccessibilityLabel(expanded ? "Read less, show the summary" : "Read more, show the full description")
    }

    private static func aboutText(_ runs: [AboutRun]) -> NSAttributedString {
        let body = Typography.body
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 2
        let out = NSMutableAttributedString()
        for run in runs {
            var font = body
            switch run.style {
            case .body: break
            case .bold: font = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
            case .italic: font = NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask)
            case .heading: font = .systemFont(ofSize: body.pointSize + 1, weight: .semibold)
            }
            out.append(NSAttributedString(string: run.text, attributes: [
                .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            ]))
        }
        return out
    }

    // MARK: - Screenshots

    private func setScreenshots(_ shots: [StoreScreenshot]) {
        shownShots = 0
        shotsGrid.setItems([])
        revealShots(Self.shotsPerStep)
    }

    @objc private func showMoreShots() { revealShots(Self.shotsPerStep) }

    private func revealShots(_ count: Int) {
        let shots = details?.screenshots ?? []
        let end = min(shots.count, shownShots + count)
        var tiles: [NSView] = []
        if shownShots < end, let appID {
            for index in shownShots..<end {
                let tile = ImageTileButton(label: "Screenshot \(index + 1), view larger")
                tile.onPress = { [weak self] in self?.openViewer(at: index + 1) }
                tiles.append(tile)
                loadImage(shots[index].thumbnail, width: 400, appID: appID) { [weak tile] image in
                    tile?.setImage(image)
                }
            }
        }
        shotsGrid.append(tiles)
        shownShots = end
        shotsCaption.stringValue = shots.count > 1 ? "Screenshots (\(shots.count))" : "Screenshots"
        shotsCaption.isHidden = shots.isEmpty
        shotsGrid.isHidden = shots.isEmpty
        let remaining = shots.count - end
        showMoreButton.isHidden = remaining <= 0
        showMoreButton.title = "Show More (\(remaining))"
        showMoreButton.setAccessibilityLabel("Show \(min(remaining, Self.shotsPerStep)) more screenshots")
    }

    // MARK: - Viewer

    // Index 0 is the header art; screenshot n is n + 1.
    private func openViewer(at index: Int) {
        guard let details, let window else { return }
        var items: [ImageViewer.Item] = []
        if let header = details.headerURL {
            items.append(.init(url: header, placeholder: headerTile.image, label: "\(details.name) header art"))
        }
        let tiles = shotsGrid.items.compactMap { $0 as? ImageTileButton }
        for (n, shot) in details.screenshots.enumerated() {
            let placeholder = n < tiles.count ? tiles[n].image : nil
            items.append(.init(url: shot.full, placeholder: placeholder,
                               label: "Screenshot \(n + 1)"))
        }
        let start = details.headerURL == nil ? index - 1 : index
        guard items.indices.contains(start) else { return }
        ImageViewer.present(over: window, items: items, index: start)
    }

    private func loadImage(_ url: String, width: CGFloat, appID: Int,
                           apply: @escaping (NSImage) -> Void) {
        let task = Task { [weak self] in
            guard let data = await SteamStoreClient.shared.imageData(for: url) else { return }
            guard let self, !Task.isCancelled, self.appID == appID,
                  let image = StoreArtLoader.decode(data, targetWidth: width) else { return }
            apply(image)
        }
        imageTasks.append(task)
    }

    @objc private func openStorePage() {
        guard let appID, let url = URL(string: "https://store.steampowered.com/app/\(appID)/") else { return }
        NSWorkspace.shared.open(url)
    }
}
