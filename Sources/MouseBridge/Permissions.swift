import Foundation
import ApplicationServices
import CoreGraphics
import AppKit

enum Permissions {
    static func accessibility(prompt: Bool = false) -> Bool {
        if AXIsProcessTrusted() { return true }
        guard prompt else { return false }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func listenAccess(prompt: Bool = false) -> Bool {
        if CGPreflightListenEventAccess() { return true }
        if prompt { return CGRequestListenEventAccess() }
        return false
    }

    static func postAccess() -> Bool {
        return CGPreflightPostEventAccess()
    }

    static func requestForClient() {
        _ = accessibility(prompt: true)
        _ = listenAccess(prompt: true)
    }

    static func requestForServer() {
        _ = accessibility(prompt: true)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}
