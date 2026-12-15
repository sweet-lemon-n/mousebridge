import AppKit

final class HeadlessRunner: NSObject, NSApplicationDelegate {
    let config: BridgeConfig
    private var client: ClientController?
    private var server: ServerController?

    init(config: BridgeConfig) {
        self.config = config
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if config.role == .client {
            let controller = ClientController(config: config)
            controller.onStatusChange = { [weak controller] in
                print("[client] \(controller?.statusMessage ?? "")")
                fflush(stdout)
            }
            client = controller
            controller.start()
        } else {
            let controller = ServerController(config: config)
            controller.onStatusChange = { [weak controller] in
                print("[server] \(controller?.statusMessage ?? "")")
                fflush(stdout)
            }
            server = controller
            controller.start()
        }
        print("[headless] role=\(config.role.rawValue) port=\(config.port) host=\(config.host) side=\(config.side.rawValue) tokenSet=\(!config.token.isEmpty)")
        fflush(stdout)
        if let seconds = Self.argumentValue("seconds").flatMap(Double.init) {
            Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        client?.shutdown()
        server?.shutdown()
    }

    static func argumentValue(_ name: String) -> String? {
        let prefix = "--\(name)="
        for arg in CommandLine.arguments where arg.hasPrefix(prefix) {
            return String(arg.dropFirst(prefix.count))
        }
        return nil
    }
}
