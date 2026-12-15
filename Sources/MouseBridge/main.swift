import AppKit

setbuf(stdout, nil)

func configFromCommandLine() -> BridgeConfig {
    var config = BridgeConfig.load()
    if let value = HeadlessRunner.argumentValue("role"), let role = AppRole(rawValue: value) {
        config.role = role
    }
    if let value = HeadlessRunner.argumentValue("host"), !value.isEmpty {
        config.host = value
    }
    if let value = HeadlessRunner.argumentValue("port"), let port = UInt16(value) {
        config.port = port
    }
    if let value = HeadlessRunner.argumentValue("side"), let side = Side(rawValue: value) {
        config.side = side
    }
    if let value = HeadlessRunner.argumentValue("token") {
        config.token = value
    }
    if CommandLine.arguments.contains("--enabled") {
        config.enabled = true
    }
    if CommandLine.arguments.contains("--disabled") {
        config.enabled = false
    }
    return config
}

if CommandLine.arguments.contains("--headless") {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let config = configFromCommandLine()
    let delegate = HeadlessRunner(config: config)
    app.delegate = delegate
    app.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
