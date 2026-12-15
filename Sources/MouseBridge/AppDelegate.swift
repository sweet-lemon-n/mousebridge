import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var config = BridgeConfig.load()
    private var client: ClientController?
    private var server: ServerController?
    private var settingsWindow: SettingsWindowController?
    private var stateTimer: Timer?
    private var lastMenuSignature = ""
    private let updateManager = UpdateManager()
    private var settingsObserver: NSObjectProtocol?
    private let showSettingsNotification = Notification.Name("local.mousebridge.show-settings")
    private let launchedInBackground = CommandLine.arguments.contains("--background")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // launchd may start us before "open -a" does; allow exactly one instance.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let identifier = Bundle.main.bundleIdentifier ?? "local.mousebridge"
        var candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        if let selfApp = NSRunningApplication(processIdentifier: ownPID),
           !candidates.contains(where: { $0.processIdentifier == ownPID }) {
            candidates.append(selfApp)
        }
        if let winner = candidates.min(by: { lhs, rhs in
            let lk = (lhs.launchDate ?? Date.distantFuture, lhs.processIdentifier)
            let rk = (rhs.launchDate ?? Date.distantFuture, rhs.processIdentifier)
            return lk < rk
        }), winner.processIdentifier != ownPID {
            winner.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
            // Give the winning (usually launchd-started) process time to install its observer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                DistributedNotificationCenter.default().post(name: self.showSettingsNotification, object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
            return
        }
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: showSettingsNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.openSettings()
        }
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        reloadControllers()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshMenu(force: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        stateTimer = timer
        if !launchedInBackground {
            openSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openSettings() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stateTimer?.invalidate()
        if let settingsObserver { DistributedNotificationCenter.default().removeObserver(settingsObserver) }
        client?.shutdown()
        server?.shutdown()
    }

    // MARK: - Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "键鼠桥")
            button.image?.isTemplate = true
            button.imagePosition = .imageOnly
            button.toolTip = "键鼠桥"
        }
        refreshMenu(force: true)
    }

    private func stateTitle() -> String {
        if !config.enabled { return "已暂停" }
        if config.role == .client {
            if !Permissions.accessibility() || !Permissions.listenAccess() {
                return "需要辅助功能 + 输入监控权限"
            }
            return client?.statusMessage ?? "未启动"
        } else {
            if !Permissions.accessibility() {
                return "需要辅助功能权限"
            }
            return server?.statusMessage ?? "未启动"
        }
    }

    private func refreshMenu(force: Bool) {
        let title = stateTitle()
        let isActive = (config.role == .client && client?.remoteActive == true) ||
                       (config.role == .server && server?.isActive == true)
        let isConnected = (config.role == .client && client?.isAuthenticated == true) ||
                          (config.role == .server && server?.authorized == true)
        let signature = "\(title)|\(config.enabled)|\(config.role.rawValue)|\(isActive)|\(isConnected)"
        guard force || signature != lastMenuSignature else { return }
        lastMenuSignature = signature

        if let button = statusItem.button {
            let symbol: String
            if !config.enabled {
                symbol = "pause.circle"
            } else if isActive {
                symbol = "keyboard.fill"
            } else if isConnected {
                symbol = "keyboard"
            } else if config.role == .client && (!Permissions.accessibility() || !Permissions.listenAccess()) {
                symbol = "exclamationmark.triangle"
            } else if config.role == .server && !Permissions.accessibility() {
                symbol = "exclamationmark.triangle"
            } else {
                symbol = "keyboard"
            }
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "键鼠桥") {
                button.image = image
                button.image?.isTemplate = true
            }
            button.toolTip = "键鼠桥 — \(title)"
        }

        let menu = NSMenu()
        let statusLine = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        let settings = NSMenuItem(title: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let toggle = NSMenuItem(title: config.enabled ? "暂停共享" : "恢复共享",
                                action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)

        if config.role == .client {
            let reconnect = NSMenuItem(title: "立即重新连接", action: #selector(reconnectNow), keyEquivalent: "")
            reconnect.target = self
            reconnect.isEnabled = config.enabled
            menu.addItem(reconnect)
        }

        let checkUpdates = NSMenuItem(title: "检查更新…", action: #selector(checkUpdatesAction), keyEquivalent: "")
        checkUpdates.target = self
        menu.addItem(checkUpdates)

        menu.addItem(.separator())
        if config.role == .client && config.enabled {
            let hint = NSMenuItem(title: "进入：右推过所选屏幕边缘 · 返回：⌃⌥⌘M",
                                  action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
        let quit = NSMenuItem(title: "退出键鼠桥", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    // MARK: - Controllers

    private func reloadControllers() {
        client?.shutdown()
        client = nil
        server?.shutdown()
        server = nil

        guard config.enabled else {
            refreshMenu(force: false)
            return
        }
        if config.role == .client {
            let c = ClientController(config: config)
            c.onStatusChange = { [weak self] in self?.refreshMenu(force: false) }
            client = c
            c.start()
        } else {
            let s = ServerController(config: config)
            s.onStatusChange = { [weak self] in self?.refreshMenu(force: false) }
            server = s
            s.start()
        }
        refreshMenu(force: false)
    }

    private func applyConfig(_ newConfig: BridgeConfig) {
        config = newConfig
        config.save()
        reloadControllers()
        refreshMenu(force: true)
    }

    // MARK: - Actions

    @objc private func openSettingsAction() {
        openSettings()
    }

    private func openSettings() {
        if settingsWindow == nil {
            let sw = SettingsWindowController(config: config)
            sw.onApply = { [weak self] newConfig in self?.applyConfig(newConfig) }
            sw.onCheckUpdate = { [weak self] in self?.checkUpdatesAction() }
            settingsWindow = sw
        }
        settingsWindow?.reload(config: config)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleEnabled() {
        config.enabled.toggle()
        config.save()
        reloadControllers()
        refreshMenu(force: true)
        settingsWindow?.reload(config: config)
    }

    @objc private func reconnectNow() {
        guard config.role == .client else { return }
        reloadControllers()
    }

    @objc private func checkUpdatesAction() {
        updateManager.checkForUpdates(manual: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
