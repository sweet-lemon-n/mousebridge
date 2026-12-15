import AppKit
import Foundation
import CryptoKit

struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: URL
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}

struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }
}

enum VersionTools {
    static func normalize(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        return text
    }

    /// Returns true when candidate is newer than current.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = normalize(candidate).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let b = normalize(current).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let ap = a.split(separator: ".").map { Int($0) ?? 0 }
        let bp = b.split(separator: ".").map { Int($0) ?? 0 }
        let n = max(ap.count, bp.count)
        for i in 0..<n {
            let av = i < ap.count ? ap[i] : 0
            let bv = i < bp.count ? bp[i] : 0
            if av != bv { return av > bv }
        }
        let aPre = normalize(candidate).contains("-")
        let bPre = normalize(current).contains("-")
        if aPre != bPre { return !aPre }
        return false
    }
}

/// Checks the public GitHub release feed and installs an update after confirmation.
final class UpdateManager {
    static let owner = "sweet-lemon-n"
    static let repo = "mousebridge"
    static let fallbackVersion = "0.1.0"

    private var checking = false
    private var downloading = false

    static var currentVersion: String {
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? fallbackVersion
    }

    private func showAlert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    func checkForUpdates(manual: Bool = true) {
        if checking { return }
        checking = true
        guard let url = URL(string: "https://api.github.com/repos/\(Self.owner)/\(Self.repo)/releases/latest") else {
            checking = false
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("MouseBridge", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                if let error {
                    if manual { self.showAlert("检查更新失败", error.localizedDescription) }
                    return
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data else {
                    if manual { self.showAlert("检查更新失败", "GitHub 返回了无法识别的响应。") }
                    return
                }
                do {
                    let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
                    let latest = VersionTools.normalize(release.tagName)
                    if VersionTools.isNewer(latest, than: Self.currentVersion) {
                        self.promptForUpdate(release, latest: latest)
                    } else if manual {
                        self.showAlert("已是最新版本", "当前版本：v\(Self.currentVersion)")
                    }
                } catch {
                    if manual { self.showAlert("检查更新失败", "无法解析更新信息：\(error.localizedDescription)") }
                }
            }
        }.resume()
    }

    private func promptForUpdate(_ release: GitHubRelease, latest: String) {
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shortNotes = notes.count > 1800 ? String(notes.prefix(1800)) + "…" : notes
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "发现新版本 v\(latest)"
        alert.informativeText = "当前版本：v\(Self.currentVersion)\n\n\(shortNotes.isEmpty ? "（发布说明为空）" : shortNotes)\n\n点击「下载并安装」后，键鼠桥会自动下载、退出并重新打开。"
        alert.addButton(withTitle: "下载并安装")
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }
        downloadAndInstall(release, latest: latest)
    }

    private func downloadAndInstall(_ release: GitHubRelease, latest: String) {
        if downloading { return }
        guard let asset = release.assets.first(where: { $0.name == "MouseBridge.zip" }) ??
                          release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }) else {
            showAlert("无法更新", "这个版本没有可下载的 zip 安装包。")
            return
        }
        downloading = true
        var request = URLRequest(url: asset.browserDownloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("MouseBridge", forHTTPHeaderField: "User-Agent")
        URLSession.shared.downloadTask(with: request) { [weak self] tempURL, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    self.downloading = false
                    self.showAlert("下载更新失败", error.localizedDescription)
                }
                return
            }
            guard let tempURL else {
                DispatchQueue.main.async {
                    self.downloading = false
                    self.showAlert("下载更新失败", "下载没有返回文件。")
                }
                return
            }
            let fm = FileManager.default
            let updateRoot = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("MouseBridge", isDirectory: true)
                .appendingPathComponent("Updates", isDirectory: true)
            let zipURL = updateRoot.appendingPathComponent("MouseBridge-\(latest).zip")
            do {
                try fm.createDirectory(at: updateRoot, withIntermediateDirectories: true)
                if fm.fileExists(atPath: zipURL.path) { try fm.removeItem(at: zipURL) }
                try fm.moveItem(at: tempURL, to: zipURL)
                if let digest = asset.digest, digest.hasPrefix("sha256:") {
                    let expected = digest.dropFirst("sha256:".count).lowercased()
                    let data = try Data(contentsOf: zipURL)
                    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard actual == expected else {
                        throw NSError(domain: "MouseBridge.Update", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "更新包的 SHA-256 校验失败"])
                    }
                }
                let extracted = updateRoot.appendingPathComponent("extracted")
                if fm.fileExists(atPath: extracted.path) { try fm.removeItem(at: extracted) }
                try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
                try self.runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, extracted.path])
                let newApp = extracted.appendingPathComponent("MouseBridge.app")
                guard fm.fileExists(atPath: newApp.path) else {
                    throw NSError(domain: "MouseBridge.Update", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "更新包里没有 MouseBridge.app"])
                }
                guard let newBundle = Bundle(url: newApp),
                      let newVersion = newBundle.infoDictionary?["CFBundleShortVersionString"] as? String,
                      VersionTools.normalize(newVersion) == latest else {
                    throw NSError(domain: "MouseBridge.Update", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "更新包版本与发布版本不一致"])
                }
                try self.runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
                DispatchQueue.main.async {
                    self.downloading = false
                    self.installPreparedApp(newApp, version: latest)
                }
            } catch {
                DispatchQueue.main.async {
                    self.downloading = false
                    self.showAlert("更新失败", error.localizedDescription)
                }
            }
        }.resume()
    }

    @discardableResult
    private func runProcess(_ path: String, _ args: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "MouseBridge.Update", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "系统命令执行失败（\(path)）：\(detail.suffix(500))"])
        }
        return process.terminationStatus
    }

    private func shellQuoted(_ text: String) -> String {
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func installPreparedApp(_ newApp: URL, version: String) {
        let target = Bundle.main.bundleURL
        let scriptURL = newApp.deletingLastPathComponent().appendingPathComponent("install_update.sh")
        let logPath = "/tmp/mousebridge-update.log"
        let script = """
        #!/bin/sh
        exec > \(shellQuoted(logPath)) 2>&1
        echo "MouseBridge update start $(date)"
        sleep 1.4
        TARGET=\(shellQuoted(target.path))
        NEW=\(shellQuoted(newApp.path))
        BACKUP="/tmp/MouseBridge-backup-$$.app"
        if [ -e "$TARGET" ]; then /bin/mv "$TARGET" "$BACKUP" || exit 1; fi
        if /usr/bin/ditto "$NEW" "$TARGET"; then
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
            /bin/rm -rf "$BACKUP"
            echo "update installed, relaunching"
            /usr/bin/open -g "$TARGET" --args --background
        else
            /bin/rm -rf "$TARGET"
            [ -e "$BACKUP" ] && /bin/mv "$BACKUP" "$TARGET"
            /usr/bin/open -g "$TARGET" --args --background
            echo "update failed, restored previous app"
            exit 1
        fi
        """
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let installer = Process()
            installer.executableURL = URL(fileURLWithPath: "/bin/sh")
            installer.arguments = [scriptURL.path]
            try installer.run()
        } catch {
            showAlert("无法启动更新安装器", error.localizedDescription)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSApp.terminate(nil)
        }
    }
}
