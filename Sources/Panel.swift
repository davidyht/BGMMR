import Cocoa

private final class CardView: NSView {
    var onHover: ((Bool) -> Void)?
    override var mouseDownCanMoveWindow: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// One row of the panel.
struct PanelEntry {
    var name: String
    var rating: Int?            // nil: not on the leaderboard
    var change: Int?            // recent rating change; nil: unknown
    var isNew = false           // tracked, but not enough history for a change yet
    var unranked = "…"          // shown when there is no rating
    var place: Int?             // place in the match
    var hero: String?
    var isOut = false           // no health left
    var isMe = false            // the user's own row
    var isMessage = false       // `name` is a sentence, not a player
}

/// Draggable, resizable (zoomable) overlay card showing the MMRs of the lobby.
final class MmrPanel: NSObject, NSWindowDelegate {
    static let shared = MmrPanel()

    private static let baseInset = NSSize(width: 12, height: 9)
    private static let primary = NSColor(white: 1.0, alpha: 0.95)
    private static let secondary = NSColor(white: 1.0, alpha: 0.80)
    private static let hero = NSColor(white: 1.0, alpha: 0.58)
    private static let faint = NSColor(white: 1.0, alpha: 0.42)
    private static let gone = NSColor(white: 1.0, alpha: 0.34)          // everything about a player who is out
    private static let own = NSColor(red: 0.56, green: 0.79, blue: 1.0, alpha: 1.0)
    private static let green = NSColor(red: 0.45, green: 0.86, blue: 0.56, alpha: 1.0)
    private static let red = NSColor(red: 1.0, green: 0.50, blue: 0.47, alpha: 1.0)
    private static let minScale: CGFloat = 0.6
    private static let maxScale: CGFloat = 3.0

    private var panel: NSPanel?
    private let card = CardView()
    private let label = NSTextField()
    private let closeButton = NSButton()
    private var moveObserver: Any?
    private var lastSetFrame: NSRect = .zero
    private var applyingFrame = false
    private var dismissed = false
    private var notice: String?
    private var lastEntries: [PanelEntry] = []
    private var lastTitle = "Players"
    private var scale: CGFloat = 1.0

    private override init() {
        super.init()
        scale = max(MmrPanel.minScale, min(MmrPanel.maxScale, CGFloat(Settings.panelScale)))
    }

    // MARK: window

    private func ensureWindow() {
        if panel != nil { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 60),
                        styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.ignoresMouseEvents = false
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.minSize = NSSize(width: 110, height: 36)
        p.delegate = self

        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.78).cgColor
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor(white: 1.0, alpha: 0.08).cgColor

        label.isBezeled = false
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true

        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = MmrPanel.secondary
        closeButton.alphaValue = 0          // shows only while the pointer is over the panel
        card.onHover = { [weak self] inside in self?.closeButton.animator().alphaValue = inside ? 1 : 0 }
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close"
        (closeButton.cell as? NSButtonCell)?.highlightsBy = []

        card.addSubview(label)
        card.addSubview(closeButton)
        p.contentView?.addSubview(card)
        panel = p

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
            guard let self, let panel = self.panel, !self.applyingFrame else { return }
            if panel.frame == self.lastSetFrame { return }
            Settings.panelFrame = panel.frame
        }
    }

    @objc private func closeClicked() { dismissed = true; hide() }

    // MARK: content

    private func truncate(_ s: String, font: NSFont, maxWidth: CGFloat) -> String {
        let a: [NSAttributedString.Key: Any] = [.font: font]
        if (s as NSString).size(withAttributes: a).width <= maxWidth { return s }
        var t = s
        while t.count > 1 {
            t = String(t.dropLast())
            if ((t + "…") as NSString).size(withAttributes: a).width <= maxWidth { return t + "…" }
        }
        return t
    }

    private func font(_ size: CGFloat, _ weight: NSFont.Weight, digits: Bool = false) -> NSFont {
        let base = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                          : NSFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    /// Recent form: ▲ gained, ▼ lost, – unchanged, "new" when there is no history yet.
    private func trend(_ entry: PanelEntry) -> (text: String, color: NSColor) {
        guard let c = entry.change else { return (entry.isNew ? "new" : "", MmrPanel.faint) }
        if c > 0 { return ("▲ \(c)", MmrPanel.green) }
        if c < 0 { return ("▼ \(-c)", MmrPanel.red) }
        return ("–", MmrPanel.faint)
    }

    /// Columns: place, name and hero (left), rating and trend (right-aligned, so digits line up).
    /// A player who is out has a thin, gray row with a line through the name.
    private func makeContent(_ entries: [PanelEntry], title: String, scale: CGFloat) -> (NSAttributedString, CGFloat) {
        let titleFont = font(10 * scale, .semibold)
        let nameFont = font(12.5 * scale, .regular), goneFont = font(12.5 * scale, .light)
        let placeFont = font(10.5 * scale, .medium, digits: true)
        let heroFont = font(10.5 * scale, .regular), goneHeroFont = font(10.5 * scale, .light)
        let mmrFont = font(12.5 * scale, .semibold, digits: true)
        let goneMmrFont = font(12.5 * scale, .light, digits: true)
        let trendFont = font(10.5 * scale, .medium, digits: true)
        func w(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }

        // Both players of a duos team have one place: show it once.
        let places = entries.enumerated().map { i, e in
            i > 0 && entries[i - 1].place == e.place ? "" : e.place.map { "\($0)" } ?? ""
        }
        let heroes = entries.map { truncate($0.hero ?? "", font: heroFont, maxWidth: 92 * scale) }
        let nameStart = entries.contains { $0.place != nil } ? w("8", placeFont) + 8 * scale : 0
        let names = entries.map { $0.isMessage ? $0.name : truncate($0.name, font: nameFont, maxWidth: 120 * scale) }
        let mmrs = entries.map { e in e.rating.map { "\($0)" } ?? e.unranked }
        let trends = entries.map { trend($0) }
        let maxTrend = trends.map { w($0.text, trendFont) }.max() ?? 0
        let nameEnd = nameStart + (names.map { w($0, nameFont) }.max() ?? 0)
        let heroWidth = heroes.map { w($0, heroFont) }.max() ?? 0
        let heroStart = nameEnd + 10 * scale
        let mmrEnd = (heroWidth > 0 ? heroStart + heroWidth : nameEnd) + (heroWidth > 0 ? 14 : 18) * scale + (mmrs.map { w($0, mmrFont) }.max() ?? 0)
        let trendEnd = maxTrend > 0 ? mmrEnd + 10 * scale + maxTrend : mmrEnd
        let contentWidth = max(trendEnd, w(title, titleFont) + 18 * scale) + 6   // the text field pads 2 pt per side

        // One fixed line height, so rows with Chinese or Korean names are not taller.
        let row = NSMutableParagraphStyle()
        row.tabStops = (nameStart > 0 ? [NSTextTab(textAlignment: .left, location: nameStart)] : [])
            + (heroWidth > 0 ? [NSTextTab(textAlignment: .left, location: heroStart)] : [])
            + [NSTextTab(textAlignment: .right, location: mmrEnd), NSTextTab(textAlignment: .right, location: trendEnd + 1)]
        row.lineBreakMode = .byClipping
        row.minimumLineHeight = 18.5 * scale
        row.maximumLineHeight = 18.5 * scale
        let titleStyle = NSMutableParagraphStyle(); titleStyle.paragraphSpacing = 2 * scale

        let res = NSMutableAttributedString()
        func add(_ s: String, _ f: NSFont, _ c: NSColor, _ p: NSParagraphStyle, strike: Bool = false) {
            var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c, .paragraphStyle: p]
            if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            res.append(NSAttributedString(string: s, attributes: a))
        }
        add(title, titleFont, MmrPanel.faint, titleStyle)
        for (i, e) in entries.enumerated() {
            let ranked = e.rating != nil
            let main = e.isMe ? MmrPanel.own.withAlphaComponent(e.isOut ? 0.55 : 1) : e.isOut ? MmrPanel.gone : MmrPanel.primary
            let quiet = e.isOut ? MmrPanel.gone : MmrPanel.faint
            add("\n", nameFont, MmrPanel.faint, i == 0 ? titleStyle : row)
            if nameStart > 0 { add(places[i] + "\t", placeFont, quiet, row) }
            add(names[i], e.isOut ? goneFont : nameFont, ranked || e.isMe || e.isOut ? main : MmrPanel.secondary, row, strike: e.isOut)
            if heroWidth > 0 { add("\t" + heroes[i], e.isOut ? goneHeroFont : heroFont, e.isOut ? MmrPanel.gone : MmrPanel.hero, row) }
            add("\t" + mmrs[i], e.isOut ? goneMmrFont : mmrFont, ranked ? main : quiet, row)
            if !trends[i].text.isEmpty { add("\t" + trends[i].text, trendFont, e.isOut ? MmrPanel.gone : trends[i].color, row) }
        }
        return (res, contentWidth)
    }

    private func layout(contentW: CGFloat, textH: CGFloat) {
        guard let cv = panel?.contentView else { return }
        card.frame = cv.bounds
        card.layer?.cornerRadius = 10 * scale
        label.frame = NSRect(x: MmrPanel.baseInset.width * scale, y: MmrPanel.baseInset.height * scale,
                             width: contentW, height: textH)
        let cb = max(11, 12 * scale)
        let gap = 7 * scale
        closeButton.frame = NSRect(x: card.bounds.width - cb - gap, y: card.bounds.height - cb - gap, width: cb, height: cb)
    }

    // MARK: public

    /// Preview shows the selected region's real top 8 players.
    func showPreview() {
        dismissed = false
        let region = Settings.region
        let title = "Top 8 · \(region.short)"
        let render: (String) -> Void = { [weak self] placeholder in
            let top = RankService.shared.topPlayers(8, region: region)
            self?.update(entries: top.isEmpty ? [PanelEntry(name: placeholder)] : top, title: title)
        }
        RankService.shared.prefetch(region: region, duos: false) { render("Leaderboard unavailable") }
        render("Loading leaderboard…")
    }

    func update(entries: [PanelEntry], title: String = "Players") {
        guard !entries.isEmpty else { hide(); return }
        if dismissed { return }
        lastEntries = entries
        lastTitle = title
        ensureWindow()
        guard let panel = panel else { return }

        let (attr, contentW) = makeContent(entries, title: title, scale: scale)
        let textH = textHeight(attr, width: contentW + 2)
        let w = contentW + MmrPanel.baseInset.width * scale * 2
        let h = textH + MmrPanel.baseInset.height * scale * 2

        let leftX: CGFloat, topY: CGFloat
        if let saved = Settings.panelFrame {
            leftX = saved.minX; topY = saved.maxY
        } else if let scr = NSScreen.main {
            leftX = scr.visibleFrame.minX + 24; topY = scr.visibleFrame.maxY - 24
        } else { leftX = 40; topY = 800 }

        let frame = clampToScreen(NSRect(x: leftX, y: topY - h, width: w, height: h))
        applyingFrame = true
        lastSetFrame = frame
        panel.setFrame(frame, display: true)
        applyingFrame = false
        layout(contentW: contentW, textH: textH)
        panel.orderFront(nil)
    }

    /// Menu zoom (reliable companion to corner-drag).
    func zoom(by delta: CGFloat) {
        setScale(scale + delta)
    }
    private func setScale(_ s: CGFloat) {
        scale = max(MmrPanel.minScale, min(MmrPanel.maxScale, s))
        Settings.panelScale = Double(scale)
        if panel?.isVisible == true { update(entries: lastEntries, title: lastTitle) }
    }

    /// Height the text field actually needs. NSTextField renders a few points taller
    /// than NSAttributedString.boundingRect estimates; sizing from boundingRect left the
    /// label too short and the text system dropped the last (8th) row. Measure via the
    /// field itself so every row is guaranteed to fit.
    private func textHeight(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        label.attributedStringValue = attr
        label.preferredMaxLayoutWidth = width
        return ceil(label.intrinsicContentSize.height)
    }

    /// Keep the panel on a visible screen — a saved frame from a since-disconnected
    /// monitor or a higher resolution could otherwise place it entirely off-screen.
    /// Pick the screen the panel *overlaps most* (not merely the one containing a
    /// corner): with monitors arranged at negative coordinates, a corner-based choice
    /// can fling the panel onto the wrong display and clip it against the seam.
    private func clampToScreen(_ frame: NSRect) -> NSRect {
        func overlap(_ s: NSScreen) -> CGFloat {
            let i = s.visibleFrame.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }
        let screen = NSScreen.screens.max { overlap($0) < overlap($1) } ?? NSScreen.main
        guard let vis = screen?.visibleFrame else { return frame }
        var f = frame
        f.size.width = min(f.width, vis.width)
        f.size.height = min(f.height, vis.height)
        f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width)
        f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
        return f
    }

    func hide() { panel?.orderOut(nil) }

    /// Hide and clear the "user closed it" flag — called at match start/end so a new game shows it again.
    func resetState() {
        if notice != nil { return }
        dismissed = false; hide()
    }

    /// Shows why BGMMR does not work, until the reason is gone (nil) or the user closes it.
    func setNotice(_ text: String?) {
        guard text != notice else { return }
        notice = text
        dismissed = false
        if let text {
            update(entries: [PanelEntry(name: text, unranked: "", isMessage: true)], title: "BGMMR")
        } else { hide() }
    }

    // MARK: NSWindowDelegate (corner-drag zoom)

    func windowDidResize(_ notification: Notification) {
        guard !applyingFrame, let panel = panel, !lastEntries.isEmpty else { return }
        let (_, naturalContentW) = makeContent(lastEntries, title: lastTitle, scale: 1.0)
        let naturalW = naturalContentW + MmrPanel.baseInset.width * 2
        guard naturalW > 1 else { return }
        scale = max(MmrPanel.minScale, min(MmrPanel.maxScale, panel.frame.width / naturalW))
        // Re-render at the new scale, filling the window the user is dragging.
        let (attr, contentW) = makeContent(lastEntries, title: lastTitle, scale: scale)
        let textH = textHeight(attr, width: contentW + 2)
        layout(contentW: contentW, textH: textH)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        Settings.panelScale = Double(scale)
        if let f = panel?.frame { Settings.panelFrame = f }   // anchor to where the user left it
        update(entries: lastEntries, title: lastTitle)        // snap to fit content at this zoom
    }
}
