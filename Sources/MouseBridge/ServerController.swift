import Foundation
import Network

/// Mac mini (controlled) side. Accepts one connection at a time from the MacBook.
/// Everything in this class runs on the main thread.
final class ServerController {
    var config: BridgeConfig
    var onStatusChange: (() -> Void)?

    private(set) var authorized = false
    private(set) var statusMessage = "未启动"
    private(set) var lastError: String?
    var isActive: Bool { return injector.active }

    private var listener: NWListener?
    private var listenerID = 0
    private var connection: NWConnection?
    private var connID = 0
    private var parser = FrameParser()
    private var retryTimer: Timer?
    private let injector = InputInjector()

    init(config: BridgeConfig) {
        self.config = config
        injector.onExitRequest = { [weak self] fraction in
            guard let self else { return }
            self.send(Wire.exit(fraction: fraction))
            self.statusMessage = "MacBook 已连接，空闲"
            self.notify()
        }
    }

    func start() {
        guard config.enabled else {
            statusMessage = "已暂停"
            notify()
            return
        }
        startListener()
    }

    func shutdown() {
        retryTimer?.invalidate()
        retryTimer = nil
        listenerID += 1
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        connID += 1
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        authorized = false
        injector.releaseAll()
        notify()
    }

    private func notify() {
        onStatusChange?()
    }

    // MARK: - Listener

    private func startListener() {
        retryTimer?.invalidate()
        retryTimer = nil
        listenerID += 1
        let id = listenerID
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil

        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            statusMessage = "端口无效"
            notify()
            return
        }
        do {
            let params = bridgeTCPParameters()
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: port)
            newListener.newConnectionHandler = { [weak self] newConnection in
                guard let self, self.listenerID == id else {
                    newConnection.cancel()
                    return
                }
                self.accept(newConnection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self, self.listenerID == id else { return }
                switch state {
                case .ready:
                    self.lastError = nil
                    if !self.authorized {
                        self.statusMessage = "等待 MacBook 连接 · 端口 \(self.config.port)"
                    }
                    self.notify()
                case .failed(let error):
                    self.lastError = "监听失败：\(error.localizedDescription)"
                    self.statusMessage = self.lastError!
                    self.notify()
                    self.listener = nil
                    self.scheduleListenerRetry()
                case .cancelled:
                    break
                default:
                    break
                }
            }
            listener = newListener
            newListener.start(queue: .main)
            statusMessage = "正在启动监听…"
            notify()
        } catch {
            lastError = "无法监听端口 \(config.port)：\(error.localizedDescription)"
            statusMessage = lastError!
            notify()
            scheduleListenerRetry()
        }
    }

    private func scheduleListenerRetry() {
        guard config.enabled else { return }
        retryTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            self?.startListener()
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    // MARK: - Connection

    private func accept(_ newConnection: NWConnection) {
        if let old = connection {
            old.stateUpdateHandler = nil
            old.cancel()
        }
        connID += 1
        let id = connID
        connection = newConnection
        parser.reset()
        authorized = false
        injector.releaseAll()
        statusMessage = "已有连接，等待认证…"
        notify()

        newConnection.stateUpdateHandler = { [weak self] state in
            guard let self, self.connID == id else { return }
            switch state {
            case .failed(let error):
                self.dropConnection("连接断开：\(error.localizedDescription)")
            case .cancelled:
                break
            default:
                break
            }
        }
        newConnection.start(queue: .main)
        receiveNext(id: id)
    }

    private func receiveNext(id: Int) {
        guard id == connID, let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, id == self.connID else { return }
            if let data, !data.isEmpty {
                guard let messages = self.parser.append(data) else {
                    self.dropConnection("协议数据异常")
                    return
                }
                for message in messages {
                    self.handleMessage(message)
                    if id != self.connID { return }
                }
            }
            if let error {
                self.dropConnection("连接断开：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.dropConnection("MacBook 断开了连接")
                return
            }
            self.receiveNext(id: id)
        }
    }

    private func send(_ data: Data) {
        guard let connection else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func dropConnection(_ message: String) {
        connID += 1
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        authorized = false
        injector.releaseAll()
        parser.reset()
        lastError = message
        statusMessage = "等待 MacBook 重新连接 · 端口 \(config.port)"
        notify()
    }

    // MARK: - Messages

    private func handleMessage(_ message: WireMessage) {
        switch message.type {
        case .hello:
            let token = String(data: message.payload, encoding: .utf8) ?? ""
            if !config.token.isEmpty && token != config.token {
                send(Wire.error("配对码不正确"))
                dropConnection("配对码不匹配，已拒绝连接")
                return
            }
            authorized = true
            lastError = nil
            send(Wire.helloAck())
            statusMessage = "MacBook 已连接，空闲"
            notify()
        case .ping:
            if let timestamp = Wire.readTimestamp(message.payload) {
                send(Wire.pong(timestamp))
            }
        case .enter:
            guard authorized, let enter = Wire.readEnter(message.payload) else { return }
            mbDebug("server enter side=\(enter.side.rawValue) fraction=\(enter.fraction)")
            injector.begin(side: enter.side, fraction: enter.fraction)
            statusMessage = "正在被 MacBook 控制"
            notify()
        case .exit:
            guard authorized else { return }
            injector.releaseAll()
            statusMessage = "MacBook 已连接，空闲"
            notify()
        case .move:
            guard authorized, let move = Wire.readMove(message.payload) else { return }
            if mbDebugEnabled { mbDebug("server move \(move.dx),\(move.dy) point=\(injector.point)") }
            injector.move(dx: move.dx, dy: move.dy)
        case .button:
            guard authorized, let button = Wire.readButton(message.payload) else { return }
            injector.button(number: button.number, down: button.down, clickState: button.clickState)
        case .scroll:
            guard authorized, let values = Wire.readScroll(message.payload) else { return }
            injector.scroll(lineX: values[0], lineY: values[1], pointX: values[2], pointY: values[3],
                            phase: values[4], momentum: values[5], continuous: values[6], count: values[7])
        case .key:
            guard authorized, let key = Wire.readKey(message.payload) else { return }
            injector.key(keyCode: key.keyCode, down: key.down, autoRepeat: key.autoRepeat)
        case .flags:
            guard authorized, let flags = Wire.readFlags(message.payload) else { return }
            injector.flagsChanged(keyCode: flags.keyCode, flags: flags.flags)
        default:
            break
        }
    }
}
