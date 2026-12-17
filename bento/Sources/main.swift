import AppKit
import CoreLocation
import MapKit

let bundleID = "com.sijie.gtime"

// Single-instance guard: if another live copy is already running, quit quietly.
let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
if !others.isEmpty {
    exit(0)
}

// MARK: - Search window

final class SearchWindowController: NSWindowController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case city(City)
        case searchOnline(String)
        case status(String)
    }

    private let searchField = NSSearchField()
    private var hintLabel: NSTextField?
    private let tableView = NSTableView()
    private var rows: [Row] = []
    private var geocodeRequest: MKGeocodingRequest?
    /// Returns true if the city was added, false if it was a duplicate (already present).
    var onAdd: ((City) -> Bool)?

    convenience init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        panel.title = L("添加城市")
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false          // keep the in-progress search alive when switching apps
        panel.contentMinSize = NSSize(width: 360, height: 220)
        self.init(window: panel)

        let content = NSView()
        panel.contentView = content

        searchField.placeholderString = L("输入城市名(中文 / 英文 / 拼音),如:北京、Tokyo、xianggang")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(searchField)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("city"))
        column.title = L("城市")
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 26
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(addSelected)

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        let hint = NSTextField(labelWithString: L("回车或双击添加 · Esc 关闭"))
        hintLabel = hint
        NotificationCenter.default.addObserver(self, selector: #selector(updateLanguage), name: BentoLanguage.changed, object: nil)
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hint)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -8),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    @objc private func updateLanguage() {
        window?.title = L("添加城市")
        searchField.placeholderString = L("输入城市名(中文 / 英文 / 拼音),如:北京、Tokyo、xianggang")
        hintLabel?.stringValue = L("回车或双击添加 · Esc 关闭")
        tableView.reloadData()
    }
    func show() {
        updateLanguage()
        // Already open (e.g. user re-picked the menu item): just refocus, keep the query.
        if window?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            window?.makeFirstResponder(searchField)
            return
        }
        rows = []
        searchField.stringValue = ""
        tableView.reloadData()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)
    }

    /// Close the panel and hand activation back to the previously frontmost app
    /// (an accessory app with no other windows would otherwise strand keyboard focus).
    private func closePanel() {
        window?.close()
        NSApp.hide(nil)
    }

    private func offsetLabel(_ tzID: String) -> String {
        guard let tz = TimeZone(identifier: tzID) else { return "" }
        let secs = tz.secondsFromGMT()
        let sign = secs < 0 ? "-" : "+"
        let h = abs(secs) / 3600
        let m = (abs(secs) % 3600) / 60
        return m == 0 ? "UTC\(sign)\(h)" : "UTC\(sign)\(h):" + String(format: "%02d", m)
    }

    private func display(_ c: City) -> String {
        let name = BentoLanguage.current.hasPrefix("zh") ? (c.zh == c.en ? c.en : "\(c.zh) \(c.en)") : c.en
        return "\(c.flag) \(name) · \(c.tzID) (\(offsetLabel(c.tzID)))"
    }

    // NSTextFieldDelegate
    func controlTextDidChange(_ obj: Notification) {
        geocodeRequest?.cancel(); geocodeRequest = nil
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = searchCities(query).map { Row.city($0) }
        if !query.isEmpty {
            rows.append(.searchOnline(query))
        }
        tableView.reloadData()
        if !rows.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private func startOnlineSearch(_ query: String) {
        geocodeRequest?.cancel(); geocodeRequest = nil
        rows = rows.filter { if case .city = $0 { return true } else { return false } }
        rows.append(.status(L("正在在线搜索 \u{201C}%@\u{201D}…", String(describing: query))))
        tableView.reloadData()
        guard let request = MKGeocodingRequest(addressString: query) else {
            rows.append(.status(L("未找到 \u{201C}%@\u{201D}", String(describing: query))))
            tableView.reloadData()
            return
        }
        request.preferredLocale = BentoLanguage.locale
        geocodeRequest = request
        request.getMapItems { [weak self] items, error in
            guard let self = self, self.geocodeRequest === request, !request.isCancelled else { return }
            self.geocodeRequest = nil
            // Stale response: the query has changed since this request started.
            let current = self.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == query else { return }

            self.rows = self.rows.filter { if case .city = $0 { return true } else { return false } }
            var found: [City] = []
            for item in items ?? [] {
                guard let tz = item.timeZone else { continue }
                let address = item.addressRepresentations
                let name = item.name ?? address?.cityName ?? query
                let dup = found.contains { $0.en == name && $0.tzID == tz.identifier }
                if dup { continue }
                let country = address?.regionName ?? ""
                found.append(City(en: name, zh: name,
                                  countryEn: country, countryZh: country,
                                  flag: flagEmoji(countryCode: address?.region?.identifier),
                                  tzID: tz.identifier))
            }
            if found.isEmpty {
                let reason = error == nil ? L("未找到 \u{201C}%@\u{201D}", String(describing: query)) : L("在线搜索失败,请检查网络后重试")
                self.rows.append(.status(reason))
            } else {
                let firstOnline = self.rows.count
                self.rows.append(contentsOf: found.map { Row.city($0) })
                self.tableView.reloadData()
                self.tableView.selectRowIndexes(IndexSet(integer: firstOnline), byExtendingSelection: false)
                self.tableView.scrollRowToVisible(firstOnline)
                return
            }
            self.tableView.reloadData()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            addSelected()
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closePanel()
            return true
        default:
            return false
        }
    }

    private func isSelectable(_ row: Row) -> Bool {
        if case .status = row { return false }
        return true
    }

    private func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        var next = (tableView.selectedRow < 0 ? 0 : tableView.selectedRow) + delta
        while next >= 0, next < rows.count, !isSelectable(rows[next]) {
            next += delta > 0 ? 1 : -1
        }
        guard next >= 0, next < rows.count else { return }
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    @objc private func addSelected() {
        let index = tableView.selectedRow >= 0 ? tableView.selectedRow : 0
        guard index < rows.count else { return }
        switch rows[index] {
        case .city(let city):
            if onAdd?(city) == false {
                NSSound.beep()
                rows = [.status(L("已添加过该时区,不重复添加"))]
                tableView.reloadData()
            } else {
                closePanel()
            }
        case .searchOnline(let query):
            startOnlineSearch(query)
        case .status:
            NSSound.beep()
        }
    }

    // NSTableViewDataSource / Delegate
    func numberOfRows(in tableView: NSTableView) -> Int {
        return rows.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        return row < rows.count && isSelectable(rows[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField {
            field = reused
        } else {
            field = NSTextField(labelWithString: "")
            field.identifier = id
            field.lineBreakMode = .byTruncatingTail
        }
        switch rows[row] {
        case .city(let c):
            field.stringValue = display(c)
            field.textColor = .labelColor
        case .searchOnline(let q):
            field.stringValue = L("🔍 在线搜索 \u{201C}%@\u{201D}(小城市、任意地名)", String(describing: q))
            field.textColor = .labelColor
        case .status(let text):
            field.stringValue = text
            field.textColor = .secondaryLabelColor
        }
        return field
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private let menuPresenter = SkinnedMenuController()
    private var timer: Timer?
    private var entries: [TimeEntry] = []
    private var use24h = false
    private lazy var searchController = SearchWindowController()
    private let defaults = UserDefaults.standard
    private lazy var scrollController = ScrollFlipController(
        settings: decodeScrollSettings(defaults.data(forKey: "scrollSettings") ?? Data()))
    private lazy var dockController = DockPinController(targetName: defaults.string(forKey: "dockPinTarget"))
    private let brightnessController = BrightnessController()
    private let caffeineController = CaffeineController()
    private lazy var currentSkin: Skin = skin(withID: defaults.string(forKey: "skinID"))
    private let wifiController = WifiController()
    private let windowSwitcher = WindowSwitcherController()
    private let networkSpeed = NetworkSpeedController()
    private let capsLock = CapsLockController()
    private let folderColors = FolderColorController()
    private let snipping = SnippingController()
    private var wifiSubmenu: NSMenu?
    private var brightnessTargets: [BrightnessTarget] = []
    private let menuDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = BentoLanguage.locale
        f.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return f
    }()

    private var launchAgentURL: URL {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(bundleID).plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        entries = decodeEntries(defaults.data(forKey: "entries") ?? Data())
        use24h = defaults.bool(forKey: "use24h")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.delegate = self
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleStatusMenu)

        searchController.onAdd = { [weak self] city in
            guard let self = self else { return false }
            if isDuplicateEntry(tzID: city.tzID, in: self.entries) { return false }
            self.entries.append(TimeEntry(en: city.en, zh: city.zh, flag: city.flag, tzID: city.tzID))
            self.saveEntries()
            self.refreshTitle()
            return true
        }

        NotificationCenter.default.addObserver(self, selector: #selector(presentationChanged), name: BentoLanguage.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(presentationChanged), name: .bentoSkinChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(localeChanged), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        presentationChanged()
        scheduleMinuteTimer()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemChanged), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(systemChanged), name: NSNotification.Name.NSSystemClockDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(systemChanged), name: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil)

        // First run: enable launch-at-login by default.
        if defaults.object(forKey: "didSetupLaunchAtLogin") == nil {
            setLaunchAtLogin(true)
            defaults.set(true, forKey: "didSetupLaunchAtLogin")
        } else if launchAtLoginEnabled() {
            // Self-heal: if the app was moved, refresh the frozen path in the plist.
            setLaunchAtLogin(true)
        }

        // Scroll settings: remember the user's choice across launches. On the very
        // first run, persist the default (mouse reverse / trackpad natural) and prompt
        // once for Accessibility so the default actually takes effect.
        if defaults.data(forKey: "scrollSettings") == nil {
            defaults.set(encodeScrollSettings(scrollController.settings), forKey: "scrollSettings")
            scrollController.apply(promptForPermission: true)
        } else {
            scrollController.apply()
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(scrollBaselineChanged),
            name: NSNotification.Name("SwipeScrollDirectionDidChangeNotification"), object: nil)

        networkSpeed.onChange = { [weak self] in self?.refreshTitle() }
        capsLock.onChange = { [weak self] in self?.refreshTitle() }
        networkSpeed.start(); capsLock.start(); snipping.start()
        windowSwitcher.start()
        if CommandLine.arguments.contains("--check-window-switcher") {
            windowSwitcher.showSettings()
        }

        // Re-apply persisted Dock pin (starts the tap if trusted and a display is pinned).
        dockController.reapply()

        // React to displays being plugged/unplugged: re-resolve the Dock pin target
        // (its display may have come/gone) and refresh brightness targets/menus.
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowSwitcher.showSettings()
        return true
    }

    @objc private func localeChanged() {
        if (defaults.string(forKey: "languageID") ?? "system") == "system" {
            DispatchQueue.main.async { NotificationCenter.default.post(name: BentoLanguage.changed, object: nil) }
        }
    }
    @objc private func presentationChanged() {
        currentSkin = skin(withID: defaults.string(forKey: "skinID"))
        NSApp.appearance = currentSkin.appearanceName.flatMap { NSAppearance(named: $0) }
        windowSwitcher.settings?.appearance = NSApp.appearance
        windowSwitcher.settings?.title = L("Bento 设置")
        refreshTitle()
    }

    @objc private func toggleStatusMenu() {
        guard let button = statusItem.button else { return }
        menuPresenter.toggle(menu: statusMenu, from: button)
    }

    @objc private func openSettings() { windowSwitcher.showSettings() }

    func applicationWillTerminate(_ notification: Notification) {
        menuPresenter.close()
        windowSwitcher.shutdown()
        networkSpeed.stop(); capsLock.stop(); snipping.stop()
    }

    @objc private func screensChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.dockController.reapply()
            self.brightnessController.refresh()
            self.refreshTitle()
        }
    }

    @objc private func scrollBaselineChanged() {
        DispatchQueue.main.async { [weak self] in self?.scrollController.apply() }
    }

    // MARK: State

    private func saveEntries() {
        defaults.set(encodeEntries(entries), forKey: "entries")
    }

    private func refreshTitle() {
        var text = statusText(entries: entries, now: Date(), local: TimeZone.current, use24h: use24h)
        if caffeineController.isActive { text = "☕️ " + text }
        if capsLock.enabled && capsLock.isOn { text = "⇪ " + text }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if let accent = currentSkin.accent { attrs[.foregroundColor] = accent }
        let title = NSMutableAttributedString(string: text, attributes: attrs)
        // Negative spacing only at flag/time boundaries, leaving the digits untouched.
        for (offset, codeUnit) in text.utf16.enumerated() where codeUnit == 0x2009 {
            title.addAttribute(.kern, value: -4.5, range: NSRange(location: offset, length: 1))
            if offset > 0 {
                let flagRange = (text as NSString).rangeOfComposedCharacterSequence(at: offset - 1)
                title.addAttribute(.kern, value: -1.5, range: flagRange)
            }
        }
        guard let button = statusItem.button else { return }
        button.attributedTitle = title
        button.image = networkSpeed.statusImage()
        button.imagePosition = .imageRight
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            button.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
        }
    }

    // MARK: Timer & system events

    // One-shot timer re-armed from the wall clock each fire, so it can't drift out of
    // alignment across NTP slews or sleep. Must run on the main thread.
    private func scheduleMinuteTimer() {
        timer?.invalidate()
        let nextMinute = (Date().timeIntervalSinceReferenceDate / 60.0).rounded(.up) * 60.0 + 0.1
        let t = Timer(fireAt: Date(timeIntervalSinceReferenceDate: nextMinute), interval: 0,
                      target: self, selector: #selector(tick), userInfo: nil, repeats: false)
        t.tolerance = 1.0  // let the kernel coalesce the wakeup; the display is minute-granular
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func tick() {
        refreshTitle()
        scheduleMinuteTimer()
    }

    // System clock/time-zone notifications are delivered on Foundation's thread, not main;
    // hop to main before touching AppKit or the run-loop timer.
    @objc private func systemChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshTitle()
            self?.scheduleMinuteTimer()
        }
    }

    // MARK: Menu

    /// A small gray section label, giving the menu visual hierarchy.
    private func sectionHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem()
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.5])
        return item
    }

    /// Two-line city row: "flag name …… big time" / small gray date.
    private func cityAttributedTitle(_ e: TimeEntry, tz: TimeZone, now: Date) -> NSAttributedString {
        let dateFmt = menuDateFormatter
        dateFmt.locale = BentoLanguage.locale
        dateFmt.setLocalizedDateFormatFromTemplate("MMMdEEE")
        dateFmt.timeZone = tz
        let name = BentoLanguage.current.hasPrefix("zh") ? (e.zh == e.en ? e.en : "\(e.zh) \(e.en)") : e.en
        let ps = NSMutableParagraphStyle()
        ps.tabStops = [NSTextTab(type: .rightTabStopType, location: 250)]
        ps.paragraphSpacingBefore = 2

        let s = NSMutableAttributedString()
        s.append(NSAttributedString(string: "\(e.flag) \(name)\t", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .paragraphStyle: ps]))
        s.append(NSAttributedString(string: timeString(now: now, tz: tz, use24h: use24h), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: currentSkin.accent ?? NSColor.labelColor,
            .paragraphStyle: ps]))
        s.append(NSAttributedString(string: "\n\(dateFmt.string(from: now))", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: ps]))
        return s
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === wifiSubmenu {
            startWifiScan(into: menu)
            return
        }
        guard menu === statusMenu else { return }
        menu.removeAllItems()
        menu.appearance = currentSkin.appearanceName.flatMap { NSAppearance(named: $0) }
        let now = Date()

        menu.addItem(sectionHeader(L("世界时钟")))
        if entries.isEmpty {
            let empty = NSMenuItem(title: L("还没有添加城市"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }

        for (i, e) in entries.enumerated() {
            guard let tz = TimeZone(identifier: e.tzID) else { continue }
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.attributedTitle = cityAttributedTitle(e, tz: tz, now: now)

            let sub = NSMenu()
            let remove = NSMenuItem(title: L("移除"), action: #selector(removeEntry(_:)), keyEquivalent: "")
            remove.target = self
            remove.tag = i
            sub.addItem(remove)
            if i > 0 {
                let up = NSMenuItem(title: L("上移"), action: #selector(moveEntryUp(_:)), keyEquivalent: "")
                up.target = self
                up.tag = i
                sub.addItem(up)
            }
            if i < entries.count - 1 {
                let down = NSMenuItem(title: L("下移"), action: #selector(moveEntryDown(_:)), keyEquivalent: "")
                down.target = self
                down.tag = i
                sub.addItem(down)
            }
            item.submenu = sub
            menu.addItem(item)
        }

        let add = NSMenuItem(title: L("添加城市…"), action: #selector(openSearch), keyEquivalent: "n")
        add.target = self
        menu.addItem(add)

        let fmt = NSMenuItem(title: L("24 小时制"), action: #selector(toggle24h), keyEquivalent: "")
        fmt.target = self
        fmt.state = use24h ? .on : .off
        menu.addItem(fmt)

        menu.addItem(.separator())
        menu.addItem(sectionHeader(L("窗口与输入")))
        menu.addItem(windowSwitcher.menuItem())
        menu.addItem(buildDockMenuItem())
        addScrollSection(to: menu)
        menu.addItem(capsLock.menuItem())

        menu.addItem(.separator())
        menu.addItem(sectionHeader(L("截图与贴图")))
        snipping.menuItems().forEach { menu.addItem($0) }

        menu.addItem(.separator())
        menu.addItem(sectionHeader(L("文件与文件夹")))
        let folderColor = NSMenuItem(title: L("文件夹着色…"), action: #selector(FolderColorController.chooseFolders), keyEquivalent: "")
        folderColor.image = NSImage(systemSymbolName: "folder.badge.gearshape", accessibilityDescription: nil)
        folderColor.target = folderColors
        menu.addItem(folderColor)

        menu.addItem(.separator())
        menu.addItem(sectionHeader(L("显示与连接")))
        menu.addItem(buildBrightnessMenuItem())
        menu.addItem(buildWifiMenuItem())
        menu.addItem(networkSpeed.menuItem())
        let caffeine = NSMenuItem(title: L("防止休眠"), action: #selector(toggleCaffeine), keyEquivalent: "")
        caffeine.image = NSImage(systemSymbolName: "cup.and.saucer", accessibilityDescription: nil)
        caffeine.target = self
        caffeine.state = caffeineController.isActive ? .on : .off
        menu.addItem(caffeine)

        menu.addItem(.separator())
        menu.addItem(sectionHeader("Bento"))
        menu.addItem(buildSkinMenuItem())
        menu.addItem(buildLanguageMenuItem())
        let login = NSMenuItem(title: L("登录时启动"), action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = launchAtLoginEnabled() ? .on : .off
        menu.addItem(login)

        let settings = NSMenuItem(title: L("Bento 设置…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: L("退出 Bento"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func openSearch() {
        searchController.show()
    }

    @objc private func removeEntry(_ sender: NSMenuItem) {
        guard sender.tag < entries.count else { return }
        entries.remove(at: sender.tag)
        saveEntries()
        refreshTitle()
    }

    @objc private func moveEntryUp(_ sender: NSMenuItem) {
        let i = sender.tag
        guard i > 0, i < entries.count else { return }
        entries.swapAt(i, i - 1)
        saveEntries()
        refreshTitle()
    }

    @objc private func moveEntryDown(_ sender: NSMenuItem) {
        let i = sender.tag
        guard i >= 0, i < entries.count - 1 else { return }
        entries.swapAt(i, i + 1)
        saveEntries()
        refreshTitle()
    }

    // MARK: Wi-Fi signal

    private func buildWifiMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: L("Wi-Fi 信号"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)
        let sub = NSMenu()
        sub.delegate = self
        let hint = NSMenuItem(title: L("打开以扫描…"), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        sub.addItem(hint)
        wifiSubmenu = sub
        root.submenu = sub
        return root
    }

    // Scan only when the Wi-Fi submenu actually opens (a scan powers up the
    // radio for a few seconds — too expensive to run on every menu open).
    // Menu mutation must happen in menuNeedsUpdate — doing it in menuWillOpen
    // stalls AppKit's menu-tracking loop.
    private func startWifiScan(into menu: NSMenu) {
        guard !wifiController.isScanning else { return }
        wifiController.requestLocationIfNeeded()
        menu.removeAllItems()
        let scanning = NSMenuItem(title: L("正在扫描附近网络…"), action: nil, keyEquivalent: "")
        scanning.isEnabled = false
        menu.addItem(scanning)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let (nets, hint) = self.wifiController.scan()
            DispatchQueue.main.async { self.populateWifiMenu(nets: nets, hint: hint) }
        }
    }

    private func populateWifiMenu(nets: [WifiNetwork], hint: String?) {
        guard let menu = wifiSubmenu else { return }
        defer { menuPresenter.refresh(menu: menu) }
        menu.removeAllItems()
        if let hint = hint {
            let item = NSMenuItem(title: hint, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }
        for n in nets {
            let level = wifiLevel(rssi: n.rssi)
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.state = n.isCurrent ? .on : .off
            let ps = NSMutableParagraphStyle()
            ps.tabStops = [NSTextTab(type: .rightTabStopType, location: 230)]
            let s = NSMutableAttributedString()
            s.append(NSAttributedString(string: "\(n.ssid)\t", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .paragraphStyle: ps]))
            let qualityColor: NSColor = level >= 3 ? .systemGreen : (level == 2 ? .systemOrange : .systemRed)
            s.append(NSAttributedString(string: "\(wifiBars(level: level)) \(wifiQualityLabel(level: level)) ", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: qualityColor,
                .paragraphStyle: ps]))
            s.append(NSAttributedString(string: "· \(n.rssi) dBm", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: ps]))
            item.attributedTitle = s
            menu.addItem(item)
        }
        if nets.isEmpty {
            let none = NSMenuItem(title: L("未发现网络"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }

    // MARK: Skins

    private func buildSkinMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: L("外观"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        let sub = NSMenu()
        for s in allSkins {
            let item = NSMenuItem(title: s.name, action: #selector(setSkin(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.id
            item.state = (s.id == currentSkin.id) ? .on : .off
            sub.addItem(item)
        }
        root.submenu = sub
        return root
    }

    private func buildLanguageMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: L("语言"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        let menu = NSMenu()
        for (id, name) in BentoLanguage.choices {
            let item = NSMenuItem(title: id == "system" ? L("跟随系统") : name, action: #selector(setLanguage(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = id
            item.state = id == (defaults.string(forKey: "languageID") ?? "system") ? .on : .off
            menu.addItem(item)
        }
        root.submenu = menu; return root
    }
    @objc private func setLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        defaults.set(id, forKey: "languageID")
        NotificationCenter.default.post(name: BentoLanguage.changed, object: nil)
    }

    @objc private func setSkin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        currentSkin = skin(withID: id)
        defaults.set(id, forKey: "skinID")
        NotificationCenter.default.post(name: .bentoSkinChanged, object: nil)
    }

    @objc private func toggleCaffeine() {
        caffeineController.toggle()
        refreshTitle()
    }

    @objc private func toggle24h() {
        use24h = !use24h
        defaults.set(use24h, forKey: "use24h")
        refreshTitle()
    }

    // MARK: Scroll direction

    private func addScrollSection(to menu: NSMenu) {
        // Refresh flips from the live system baseline so the tap state is current.
        scrollController.apply()
        let s = scrollController.settings
        let baseline = systemNaturalScrolling()

        let mouseItem = NSMenuItem()
        mouseItem.view = scrollRow(L("鼠标滚动"), current: s.mouse, tag: 0)
        menu.addItem(mouseItem)
        let tpItem = NSMenuItem()
        tpItem.view = scrollRow(L("触控板滚动"), current: s.trackpad, tag: 1)
        menu.addItem(tpItem)

        let flips = computeFlips(settings: s, baselineNatural: baseline)
        if shouldRunTap(flips) && !hasAccessibilityPermission(prompt: false) {
            let perm = NSMenuItem(title: L("⚠️ 授予辅助功能权限…"), action: #selector(openAccessibilitySettings), keyEquivalent: "")
            perm.target = self
            menu.addItem(perm)
        }
    }

    /// A device row: name on the left, a two-segment toggle button on the right —
    /// left segment = 自然, right segment = 反转. tag 0 = mouse, 1 = trackpad.
    private func scrollRow(_ name: String, current: ScrollDir, tag: Int) -> NSView {
        let width: CGFloat = 280, height: CGFloat = 30
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let label = NSTextField(labelWithString: name)
        label.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        label.frame = NSRect(x: 20, y: 6, width: 110, height: 18)
        container.addSubview(label)

        let seg = NSSegmentedControl(labels: [L("自然"), L("反转")], trackingMode: .selectOne,
                                     target: self, action: #selector(scrollSegChanged(_:)))
        seg.segmentDistribution = .fillEqually
        seg.selectedSegment = (current == .reverse) ? 1 : 0
        seg.tag = tag
        seg.frame = NSRect(x: 132, y: 3, width: width - 132 - 16, height: 22)
        container.addSubview(seg)
        return container
    }

    private func applyScroll(_ s: ScrollSettings) {
        defaults.set(encodeScrollSettings(s), forKey: "scrollSettings")
        scrollController.apply(s, promptForPermission: true)
    }

    @objc private func scrollSegChanged(_ sender: NSSegmentedControl) {
        let dir: ScrollDir = sender.selectedSegment == 1 ? .reverse : .natural
        var s = scrollController.settings
        if sender.tag == 0 { s.mouse = dir } else { s.trackpad = dir }
        applyScroll(s)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Dock pin

    private func buildDockMenuItem() -> NSMenuItem {
        dockController.reapply()   // re-resolve target + orientation from live state
        let displays = listDockDisplays()
        let current = dockController.targetName

        let root = NSMenuItem(title: L("Dock 固定"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        let sub = NSMenu()

        let off = NSMenuItem(title: L("关闭(不固定)"), action: #selector(setDockTarget(_:)), keyEquivalent: "")
        off.target = self
        off.state = current == nil ? .on : .off
        sub.addItem(off)

        for d in displays {
            let title = d.isMain ? L("%@(主)", String(describing: d.name)) : d.name
            let item = NSMenuItem(title: title, action: #selector(setDockTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = d.name
            item.state = (current == d.name) ? .on : .off
            sub.addItem(item)
        }

        sub.addItem(.separator())
        if let cur = currentDockDisplayID(), let info = displays.first(where: { $0.id == cur }) {
            let line = NSMenuItem(title: L("Dock 当前在:%@", String(describing: info.name)), action: nil, keyEquivalent: "")
            line.isEnabled = false
            sub.addItem(line)
        }

        root.submenu = sub
        return root
    }

    @objc private func setDockTarget(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String   // nil = 关闭(不固定)
        if let name = name {
            defaults.set(name, forKey: "dockPinTarget")
        } else {
            defaults.removeObject(forKey: "dockPinTarget")
        }
        dockController.setTarget(name, promptForPermission: true)
        if let name = name {
            let alert = NSAlert()
            alert.messageText = L("已把 Dock 固定到「%@」", String(describing: name))
            alert.informativeText = L("请把鼠标移到该屏幕的底部边缘,Dock 就会迁移过去;之后会一直固定在这块屏,不再乱跑。")
            alert.addButton(withTitle: L("好"))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    // MARK: Display brightness

    private func buildBrightnessMenuItem() -> NSMenuItem {
        brightnessController.refresh()
        brightnessTargets = brightnessController.targets

        let root = NSMenuItem(title: L("显示器亮度"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: nil)
        let sub = NSMenu()
        if brightnessTargets.isEmpty {
            let none = NSMenuItem(title: L("未检测到显示器"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for (i, t) in brightnessTargets.enumerated() {
            let item = NSMenuItem()
            item.view = brightnessRow(for: t, index: i)
            sub.addItem(item)
        }
        root.submenu = sub
        return root
    }

    private func brightnessRow(for t: BrightnessTarget, index: Int) -> NSView {
        let width: CGFloat = 340, height: CGFloat = 72
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let label = NSTextField(labelWithString: "🔆 \(t.name)")
        label.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = t.supported ? .labelColor : .secondaryLabelColor
        label.frame = NSRect(x: 20, y: 50, width: width - 40, height: 16)
        container.addSubview(label)

        let slider = NSSlider(value: Double(brightnessController.currentPercent(t)),
                              minValue: 0, maxValue: 100,
                              target: self, action: #selector(brightnessChanged(_:)))
        slider.frame = NSRect(x: 20, y: 27, width: width - 40, height: 20)
        slider.isEnabled = t.supported
        slider.isContinuous = false
        slider.tag = index
        container.addSubview(slider)
        let status = NSTextField(labelWithString: t.status.isEmpty ? "\(brightnessController.currentPercent(t))%" : t.status)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.frame = NSRect(x: 20, y: 7, width: width - 40, height: 16)
        status.tag = 1001
        container.addSubview(status)

        return container
    }

    @objc private func brightnessChanged(_ sender: NSSlider) {
        guard sender.tag >= 0, sender.tag < brightnessTargets.count else { return }
        let t = brightnessTargets[sender.tag]
        brightnessController.setPercent(t, Int(sender.doubleValue.rounded()))
        sender.doubleValue = Double(brightnessController.currentPercent(t))
        if let status = sender.superview?.viewWithTag(1001) as? NSTextField {
            status.stringValue = t.status.isEmpty ? "\(Int(sender.doubleValue))%" : t.status
            status.toolTip = status.stringValue
        }
    }

    // MARK: Launch at login (LaunchAgent; SMAppService needs a newer SDK than this box has)

    private func launchAtLoginEnabled() -> Bool {
        return FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        let fm = FileManager.default
        if on {
            let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
            let plist: [String: Any] = [
                "Label": bundleID,
                "ProgramArguments": [exe],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
            ]
            try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            (plist as NSDictionary).write(to: launchAgentURL, atomically: true)
        } else {
            try? fm.removeItem(at: launchAgentURL)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        setLaunchAtLogin(!launchAtLoginEnabled())
    }
}

// MARK: - Entry point

/// Minimal Edit menu so the standard clipboard shortcuts work inside the search field.
/// An accessory app has no menu bar, but Cmd-key equivalents still route through mainMenu.
func makeEditMenu() -> NSMenu {
    let mainMenu = NSMenu()
    let editItem = NSMenuItem()
    mainMenu.addItem(editItem)
    let editMenu = NSMenu(title: "Edit")
    editItem.submenu = editMenu
    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    return mainMenu
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.mainMenu = makeEditMenu()
app.run()
