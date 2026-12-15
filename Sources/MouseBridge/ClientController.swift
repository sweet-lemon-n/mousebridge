import Foundation
import CoreGraphics
import Network

private func mbClientTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let c = Unmanaged<ClientController>.fromOpaque(refcon).takeUnretainedValue()
    return c.handleTap(type: type, event: event)
}

/// MacBook (control) side.
/// Everything in this class runs on the main thread.
final class ClientController {
    var config: BridgeConfig
    var onStatusChange: (() -> Void)?

    private(set) var isAuthenticated = false
    private(set) var remoteActive = false
    private(set) var statusMessage = "未启动"
    private(set) var lastError: String?

    private var connection: NWConnection?
    private var connID = 0
    private var parser = FrameParser()
    private var reconnectTimer: Timer?
    private var heartbeatTimer: Timer?
    private var reconnectDelay: TimeInterval = 0.5
    private var lastPong = Date()
    private var ignoreMouseUntil = Date.distantPast
    private var localAnchor = CGPoint.zero

    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?

    init(config: BridgeConfig) {
        self.config = config
    }

    // MARK: - Lifecycle

    func start() {
        guard config.enabled else {
            statusMessage = "已暂停"
            notify()
            return
        }
        _ = installTapIfNeeded()
        startHeartbeatTimer()
        connectNow()
    }

    func shutdown() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        connID += 1
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        if remoteActive { exitRemote(warpTo: nil, sendExit: true) }
        uninstallTap()
        isAuthenticated = false
        notify()
    }

    private func notify() {
        onStatusChange?()
    }

    // MARK: - Network

    private func scheduleReconnect() {
        guard config.enabled else { return }
        reconnectTimer?.invalidate()
        let delay = reconnectDelay
        reconnectDelay = min(4.0, reconnectDelay * 1.6)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.connectNow()
        }
        RunLoop.main.add(timer, forMode: .common)
        reconnectTimer = timer
    }

    private func connectNow() {
        guard config.enabled else { return }
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        parser.reset()
        isAuthenticated = false
        connID += 1
        let id = connID

        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            statusMessage = "端口无效"
            notify()
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: bridgeTCPParameters())
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.connID == id, self.connection === connection else { return }
            switch state {
            case .ready:
                self.reconnectTimer?.invalidate()
                self.reconnectTimer = nil
                self.lastError = nil
                self.statusMessage = "正在认证…"
                self.send(Wire.hello(token: self.config.token))
                self.receiveNext(id: id)
                self.notify()
            case .waiting(let error):
                self.statusMessage = "等待 Mac mini：\(error.localizedDescription)"
                self.notify()
                // NWConnection can sit in .waiting forever after "connection refused".
                // Recreate a fresh connection so the service starts working once Mac mini starts.
                self.scheduleReconnect()
            case .failed(let error):
                self.lostConnection("连接失败：\(error.localizedDescription)")
            case .cancelled:
                break
            default:
                break
            }
        }
        connection.start(queue: .main)
        statusMessage = "正在连接 \(config.host):\(config.port)…"
        notify()
    }

    private func receiveNext(id: Int) {
        guard id == connID, let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, id == self.connID else { return }
            if let data, !data.isEmpty {
                guard let messages = self.parser.append(data) else {
                    self.lostConnection("协议数据异常")
                    return
                }
                for message in messages {
                    self.handleMessage(message)
                    if id != self.connID { return }
                }
            }
            if let error {
                self.lostConnection("连接中断：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.lostConnection("Mac mini 断开了连接")
                return
            }
            self.receiveNext(id: id)
        }
    }

    private func send(_ data: Data) {
        guard let connection else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func handleMessage(_ message: WireMessage) {
        switch message.type {
        case .helloAck:
            isAuthenticated = true
            lastError = nil
            lastPong = Date()
            reconnectDelay = 0.5
            statusMessage = "已连接 Mac mini · 向右推过屏幕边缘开始控制"
            notify()
        case .pong:
            lastPong = Date()
        case .error:
            let text = String(data: message.payload, encoding: .utf8) ?? "未知错误"
            lostConnection("Mac mini 拒绝连接：\(text)")
        case .exit:
            let fraction = Wire.readExitFraction(message.payload)
            mbDebug("received server exit fraction=\(String(describing: fraction))")
            exitRemote(warpTo: fraction, sendExit: false)
        default:
            break
        }
    }

    private func lostConnection(_ message: String) {
        connID += 1
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        isAuthenticated = false
        if remoteActive { exitRemote(warpTo: nil, sendExit: false) }
        parser.reset()
        lastError = message
        statusMessage = message
        notify()
        scheduleReconnect()
    }

    // MARK: - Event tap

    private static let eventTypes: [CGEventType] = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        .scrollWheel, .keyDown, .keyUp, .flagsChanged
    ]

    @discardableResult
    private func installTapIfNeeded() -> Bool {
        if eventTap != nil { return true }
        guard Permissions.accessibility(), Permissions.listenAccess() else { return false }
        var mask: CGEventMask = 0
        for type in Self.eventTypes { mask |= (CGEventMask(1) << CGEventMask(type.rawValue)) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: mbClientTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            statusMessage = "无法创建事件监听，请检查辅助功能和输入监控权限"
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        tapSource = source
        return true
    }

    private func uninstallTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = tapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        tapSource = nil
    }

    func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            if remoteActive { exitRemote(warpTo: nil, sendExit: true) }
            return Unmanaged.passUnretained(event)
        }

        // Ignore events we injected ourselves; this also makes local loopback tests possible.
        if event.getIntegerValueField(.eventSourceUserData) == InputInjector.magic {
            return Unmanaged.passUnretained(event)
        }

        if remoteActive {
            switch type {
            case .keyDown:
                let code = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
                let combo: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
                if code == 46 && (event.flags.rawValue & combo.rawValue) == combo.rawValue {
                    mbDebug("hotkey exit")
                    exitRemote(warpTo: nil, sendExit: true)
                    return nil
                }
                let repeatFlag = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                send(Wire.key(keyCode: code, down: true, autoRepeat: repeatFlag))
                return nil
            case .keyUp:
                let code = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
                send(Wire.key(keyCode: code, down: false, autoRepeat: false))
                return nil
            case .flagsChanged:
                let code = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
                send(Wire.flags(keyCode: code, flags: event.flags.rawValue))
                return nil
            case .scrollWheel:
                let lineY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                let lineX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
                let pointY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                let pointX = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
                let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
                let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
                let count = event.getIntegerValueField(.scrollWheelEventScrollCount)
                send(Wire.scroll(lineX: Int32(clamping: lineX), lineY: Int32(clamping: lineY),
                                 pointX: Int32(clamping: pointX), pointY: Int32(clamping: pointY),
                                 phase: Int32(clamping: phase), momentum: Int32(clamping: momentum),
                                 continuous: Int32(clamping: continuous), count: Int32(clamping: count)))
                return nil
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                 .otherMouseDown, .otherMouseUp:
                let number: Int32
                switch type {
                case .leftMouseDown, .leftMouseUp: number = 0
                case .rightMouseDown, .rightMouseUp: number = 1
                default: number = Int32(clamping: event.getIntegerValueField(.mouseEventButtonNumber))
                }
                let down = (type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown)
                let click = UInt16(clamping: event.getIntegerValueField(.mouseEventClickState))
                send(Wire.button(number: number, down: down, clickState: click))
                return nil
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                if Date() < ignoreMouseUntil { return nil }
                forwardMotion(event)
                return nil
            default:
                return Unmanaged.passUnretained(event)
            }
        }

        if type == .mouseMoved, isAuthenticated, config.enabled, Date() >= ignoreMouseUntil,
           shouldEnterRemote(from: event) {
            enterRemote(event)
            forwardMotion(event)
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func shouldEnterRemote(from event: CGEvent) -> Bool {
        let b = CGDisplayBounds(CGMainDisplayID())
        let p = event.location
        let dx = event.getIntegerValueField(.mouseEventDeltaX)
        let dy = event.getIntegerValueField(.mouseEventDeltaY)
        switch config.side {
        case .right:
            return p.x >= b.maxX - 1 && dx > 0
        case .left:
            return p.x <= b.minX + 1 && dx < 0
        case .top:
            return p.y <= b.minY + 1 && dy < 0
        case .bottom:
            return p.y >= b.maxY - 1 && dy > 0
        }
    }

    private func enterRemote(_ event: CGEvent) {
        guard isAuthenticated else { return }
        let b = CGDisplayBounds(CGMainDisplayID())
        let p = event.location
        let fraction: Double
        switch config.side {
        case .left, .right:
            fraction = Double((p.y - b.minY) / b.height)
        case .top, .bottom:
            fraction = Double((p.x - b.minX) / b.width)
        }
        remoteActive = true
        ignoreMouseUntil = Date().addingTimeInterval(0.2)
        localAnchor = event.location
        lastPong = Date()
        mbDebug("enter remote side=\(config.side.rawValue) fraction=\(fraction) loc=\(event.location) delta=\(event.getIntegerValueField(.mouseEventDeltaX)),\(event.getIntegerValueField(.mouseEventDeltaY))")
        send(Wire.enter(side: config.side, fraction: fraction))
        _ = CGDisplayHideCursor(CGMainDisplayID())
        statusMessage = "正在控制 Mac mini · 推回边缘或按 ⌃⌥⌘M 返回"
        notify()
    }

    private func exitRemote(warpTo fraction: Double?, sendExit: Bool) {
        guard remoteActive else { return }
        remoteActive = false
        ignoreMouseUntil = Date().addingTimeInterval(0.2)
        mbDebug("exit remote warp=\(String(describing: fraction)) sendExit=\(sendExit) cursor=\(CGEvent(source: nil)?.location ?? .zero)")
        _ = CGDisplayShowCursor(CGMainDisplayID())
        if sendExit { send(Wire.exit()) }
        if let fraction {
            warpLocalPointer(toEdgeFraction: fraction)
        }
        statusMessage = "已连接 Mac mini · 向右推过屏幕边缘开始控制"
        notify()
    }

    private func warpLocalPointer(toEdgeFraction fraction: Double) {
        let b = CGDisplayBounds(CGMainDisplayID())
        let f = min(1.0, max(0.0, fraction))
        var p: CGPoint
        switch config.side {
        case .right:
            p = CGPoint(x: b.maxX - 1, y: b.minY + b.height * CGFloat(f))
        case .left:
            p = CGPoint(x: b.minX, y: b.minY + b.height * CGFloat(f))
        case .top:
            p = CGPoint(x: b.minX + b.width * CGFloat(f), y: b.minY)
        case .bottom:
            p = CGPoint(x: b.minX + b.width * CGFloat(f), y: b.maxY - 1)
        }
        CGWarpMouseCursorPosition(p)
    }

    private func forwardMotion(_ event: CGEvent) {
        let dx = event.getIntegerValueField(.mouseEventDeltaX)
        let dy = event.getIntegerValueField(.mouseEventDeltaY)
        if dx != 0 || dy != 0 {
            send(Wire.move(dx: Int32(clamping: dx), dy: Int32(clamping: dy)))
        }
        // Deleting a mouse event in the tap stops application delivery, but the
        // WindowServer may still move the physical cursor. Pin it back to the
        // edge so the MacBook pointer does not wander around while it is remote.
        if remoteActive {
            CGWarpMouseCursorPosition(localAnchor)
        }
    }

    // MARK: - Heartbeat / permissions

    private func startHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.eventTap == nil && self.config.enabled {
                _ = self.installTapIfNeeded()
            }
            if self.isAuthenticated {
                self.send(Wire.ping(UInt64(Date().timeIntervalSince1970 * 1000)))
            }
            if self.remoteActive && Date().timeIntervalSince(self.lastPong) > 3.0 {
                mbDebug("heartbeat timeout -> exit")
                self.exitRemote(warpTo: nil, sendExit: true)
                self.statusMessage = "连接响应超时，已释放鼠标键盘；正在重连…"
                self.notify()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }
}
