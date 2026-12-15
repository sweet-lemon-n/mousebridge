import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onApply: ((BridgeConfig) -> Void)?
    var onCheckUpdate: (() -> Void)?

    private var original: BridgeConfig
    private let orderedSides: [Side] = [.right, .left, .top, .bottom]

    private var rolePopup: NSPopUpButton!
    private var hostField: NSTextField!
    private var portField: NSTextField!
    private var sidePopup: NSPopUpButton!
    private var tokenField: NSTextField!
    private var axStatus: NSTextField!
    private var inputStatus: NSTextField!
    private var permissionTimer: Timer?

    init(config: BridgeConfig) {
        original = config
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "键鼠桥设置"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildUI()
        reload(config: config)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func textLabel(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                           color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        return label
    }

    private func row(_ name: String, _ control: NSView) -> NSStackView {
        let label = textLabel(name)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        return stack
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return box
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 24)
        ])

        stack.addArrangedSubview(textLabel("键鼠桥", size: 22, weight: .bold))
        stack.addArrangedSubview(textLabel("把 MacBook 的键盘和触控板，通过局域网共享给 Mac mini。", color: .secondaryLabelColor))
        stack.addArrangedSubview(separator())

        rolePopup = NSPopUpButton()
        rolePopup.addItems(withTitles: ["MacBook（控制端）", "Mac mini（被控端）"])
        rolePopup.target = self
        rolePopup.action = #selector(roleChanged)
        rolePopup.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(row("本机角色", rolePopup))

        hostField = NSTextField(string: "")
        hostField.placeholderString = "例如 192.168.110.185"
        hostField.widthAnchor.constraint(equalToConstant: 220).isActive = true
        portField = NSTextField(string: "")
        portField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let hostRow = NSStackView(views: [hostField, textLabel("端口"), portField])
        hostRow.orientation = .horizontal
        hostRow.alignment = .centerY
        hostRow.spacing = 8
        stack.addArrangedSubview(row("对端地址", hostRow))

        sidePopup = NSPopUpButton()
        sidePopup.addItems(withTitles: ["屏幕右边缘（推荐）", "屏幕左边缘", "屏幕顶部边缘", "屏幕底部边缘"])
        sidePopup.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(row("从哪边进入", sidePopup))

        tokenField = NSTextField(string: "")
        tokenField.placeholderString = "可留空；两端填写相同配对码可防止局域网上别人误连"
        tokenField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        stack.addArrangedSubview(row("配对码", tokenField))

        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(textLabel("权限", size: 14, weight: .semibold))
        axStatus = textLabel("辅助功能：检测中…")
        inputStatus = textLabel("输入监控：检测中…")
        stack.addArrangedSubview(axStatus)
        stack.addArrangedSubview(inputStatus)

        let permissionButtons = NSStackView(views: [
            button("请求权限（弹出系统提示）", #selector(requestPermissions)),
            button("打开辅助功能设置", #selector(openAccessSettings)),
            button("打开输入监控设置", #selector(openInputSettings))
        ])
        permissionButtons.orientation = .horizontal
        permissionButtons.spacing = 8
        stack.addArrangedSubview(permissionButtons)

        let updateRow = NSStackView(views: [
            button("检查更新…", #selector(checkUpdates)),
            textLabel("当前版本 v\(UpdateManager.currentVersion)", color: .secondaryLabelColor)
        ])
        updateRow.orientation = .horizontal
        updateRow.alignment = .centerY
        updateRow.spacing = 10
        stack.addArrangedSubview(updateRow)

        let note = textLabel("使用说明：\n1. 首次使用先点「请求权限」，在 系统设置 → 隐私与安全性 → 辅助功能 中打开「键鼠桥」。MacBook 端还需要在「输入监控」中打开「键鼠桥」。\n2. 授权后如果状态没有变化，请退出并重新打开键鼠桥。\n3. MacBook 端：把指针推到所选的屏幕边缘即可进入 Mac mini；推回反方向边缘或按 ⌃⌥⌘M 返回。\n4. Mac mini 端只需要「辅助功能」权限；连接端口为 TCP。")
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 560
        note.widthAnchor.constraint(equalToConstant: 560).isActive = true
        stack.addArrangedSubview(note)

        let buttonRow = NSStackView(views: [
            button("关闭", #selector(closeWindow)),
            button("保存并应用", #selector(applySettings), emphasized: true)
        ])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10
        stack.addArrangedSubview(buttonRow)

        window?.contentView?.layoutSubtreeIfNeeded()
        if let h = window?.contentView?.fittingSize.height {
            window?.setContentSize(NSSize(width: 620, height: max(560, h + 45)))
        }
    }

    private func button(_ title: String, _ action: Selector, emphasized: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        if emphasized { b.keyEquivalent = "\r" }
        return b
    }

    func reload(config: BridgeConfig) {
        original = config
        rolePopup.selectItem(at: config.role == .client ? 0 : 1)
        hostField.stringValue = config.host
        portField.stringValue = String(config.port)
        tokenField.stringValue = config.token
        if let idx = orderedSides.firstIndex(of: config.side) {
            sidePopup.selectItem(at: idx)
        }
        roleChanged()
        updatePermissionLabels()
        startPermissionTimerIfNeeded()
    }

    private func startPermissionTimerIfNeeded() {
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            self?.updatePermissionLabels()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func selectedRole() -> AppRole {
        return rolePopup.indexOfSelectedItem == 0 ? .client : .server
    }

    @objc private func roleChanged() {
        let isClient = selectedRole() == .client
        hostField.isEnabled = isClient
        sidePopup.isEnabled = isClient
        updatePermissionLabels()
    }

    private func updatePermissionLabels() {
        let ax = Permissions.accessibility()
        let input = Permissions.listenAccess()
        axStatus.stringValue = "辅助功能：\(ax ? "已授权" : "未授权")"
        axStatus.textColor = ax ? .systemGreen : .systemOrange
        if selectedRole() == .client {
            inputStatus.stringValue = "输入监控：\(input ? "已授权" : "未授权")"
            inputStatus.textColor = input ? .systemGreen : .systemOrange
        } else {
            inputStatus.stringValue = "输入监控：被控端不需要（只需辅助功能）"
            inputStatus.textColor = .secondaryLabelColor
        }
    }

    @objc private func requestPermissions() {
        if selectedRole() == .client {
            Permissions.requestForClient()
        } else {
            Permissions.requestForServer()
        }
        updatePermissionLabels()
    }

    @objc private func openAccessSettings() {
        Permissions.openAccessibilitySettings()
    }

    @objc private func openInputSettings() {
        Permissions.openInputMonitoringSettings()
    }

    @objc private func checkUpdates() {
        onCheckUpdate?()
    }

    @objc private func closeWindow() {
        window?.close()
    }

    @objc private func applySettings() {
        let portText = portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(portText), port >= 1024 else {
            let alert = NSAlert()
            alert.messageText = "端口无效"
            alert.informativeText = "端口需要是 1024 到 65535 之间的整数。"
            alert.runModal()
            return
        }
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if selectedRole() == .client && host.isEmpty {
            let alert = NSAlert()
            alert.messageText = "缺少 Mac mini 地址"
            alert.informativeText = "请填写 Mac mini 在局域网中的 IP 地址。"
            alert.runModal()
            return
        }
        var newConfig = original
        newConfig.role = selectedRole()
        newConfig.host = host
        newConfig.port = port
        newConfig.side = orderedSides[max(0, min(orderedSides.count - 1, sidePopup.indexOfSelectedItem))]
        newConfig.token = tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        newConfig.enabled = original.enabled
        newConfig.save()
        onApply?(newConfig)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }
}
