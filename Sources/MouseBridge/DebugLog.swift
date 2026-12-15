import Foundation

let mbDebugEnabled = ProcessInfo.processInfo.environment["MOUSEBRIDGE_DEBUG"] == "1"

func mbDebug(_ message: String) {
    if mbDebugEnabled {
        print("[dbg] \(message)")
        fflush(stdout)
    }
}
