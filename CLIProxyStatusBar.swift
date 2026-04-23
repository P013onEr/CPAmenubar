import AppKit
import Darwin
import Foundation
import ServiceManagement
import UserNotifications

private let appName = "CPA menubar"
private let baseURL = URL(string: "http://127.0.0.1:8317")!
private let managementKey = "local-admin-key"
private let apiKey = "local-api-key"
private let aboutURL = URL(string: "https://CodeinCD.com")!

enum ServiceStatus {
    case running
    case unhealthy
    case stopped
}

struct UsageWindow: Decodable {
    let used_percent: Int?
    let reset_at: Int?
}

struct RateLimitPayload: Decodable {
    let primary_window: UsageWindow?
    let secondary_window: UsageWindow?
}

struct QuotaPayload: Decodable {
    let email: String?
    let plan_type: String?
    let rate_limit: RateLimitPayload?
}

struct AuthIDToken: Decodable {
    let plan_type: String?
}

struct AuthFile: Decodable {
    let email: String?
    let auth_index: String?
    let status: String?
    let provider: String?
    let id_token: AuthIDToken?
}

struct AuthFilesResponse: Decodable {
    let files: [AuthFile]
}

struct APICallResponse: Decodable {
    let status_code: Int
    let body: String
}

struct ReleaseMetadata: Codable {
    let tag: String
    let commit: String
    let assetName: String?
    let downloadedAt: String?
}

struct GitHubRelease {
    let tag_name: String
    let html_url: String
    let asset_name: String
    let browser_download_url: String
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let fileManager = FileManager.default
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let appSupportRoot: URL
    private let serviceRoot: URL
    private let configURL: URL
    private let authsURL: URL
    private let logsURL: URL
    private let stdoutLogURL: URL
    private let stderrLogURL: URL
    private let pidFileURL: URL
    private let bundledBinaryURL: URL
    private let bundledStaticURL: URL?
    private let runtimeBinaryURL: URL
    private let runtimeVersionURL: URL
    private let bundledVersionURL: URL
    private let statusIconFillURL: URL
    private let statusIconLineURL: URL

    private var timer: Timer?
    private var loginItemError: String?
    private var serviceActionMessage: String?
    private var serviceProcess: Process?
    private var currentReleaseMetadata = ReleaseMetadata(tag: "unknown", commit: "-", assetName: nil, downloadedAt: nil)
    private var latestRelease: GitHubRelease?
    private var latestReleaseError: String?
    private var isCheckingRelease = false
    private var isUpdatingRelease = false
    private var lastReleaseCheckAt: Date?

    override init() {
        let appSupportBase = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appSupportRoot = appSupportBase.appendingPathComponent(appName, isDirectory: true)
        serviceRoot = appSupportRoot.appendingPathComponent("CLIProxyAPI", isDirectory: true)
        configURL = serviceRoot.appendingPathComponent("config.yaml")
        authsURL = serviceRoot.appendingPathComponent("auths", isDirectory: true)
        logsURL = serviceRoot.appendingPathComponent("logs", isDirectory: true)
        stdoutLogURL = logsURL.appendingPathComponent("cliproxyapi.stdout.log")
        stderrLogURL = logsURL.appendingPathComponent("cliproxyapi.stderr.log")
        pidFileURL = serviceRoot.appendingPathComponent("cli-proxy-api.pid")
        runtimeBinaryURL = serviceRoot.appendingPathComponent("bin/cli-proxy-api")
        runtimeVersionURL = serviceRoot.appendingPathComponent("bin/release-metadata.json")
        let resourceRoot = Bundle.main.resourceURL ?? URL(fileURLWithPath: NSTemporaryDirectory())
        bundledBinaryURL = resourceRoot.appendingPathComponent("cli-proxy-api")
        bundledVersionURL = resourceRoot.appendingPathComponent("release-metadata.json")
        let staticCandidate = resourceRoot.appendingPathComponent("static", isDirectory: true)
        bundledStaticURL = FileManager.default.fileExists(atPath: staticCandidate.path) ? staticCandidate : nil
        statusIconFillURL = resourceRoot.appendingPathComponent("dashboard-3-fill.png")
        statusIconLineURL = resourceRoot.appendingPathComponent("dashboard-3-line.png")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        requestNotificationPermission()
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.imageScaling = .scaleProportionallyUpOrDown
        statusItem.button?.image = makeStatusImage(for: .stopped)
        statusItem.menu = menu
        do {
            try ensureRuntimeLayout()
            currentReleaseMetadata = loadCurrentReleaseMetadata()
        } catch {
            serviceActionMessage = "初始化失败：\(error.localizedDescription)"
        }
        rebuildMenu(serviceStatus: .stopped, quotaItems: [], error: nil)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    @objc private func refreshAction() {
        refresh()
    }

    @objc private func startService() {
        serviceActionMessage = "正在启动服务"
        do {
            try ensureRuntimeLayout()
        } catch {
            serviceActionMessage = "初始化失败：\(error.localizedDescription)"
            refresh()
            return
        }

        if isServiceHealthy() {
            serviceActionMessage = "服务已在运行"
            refresh()
            return
        }

        if isEmbeddedServiceRunning() {
            serviceActionMessage = "服务进程存在，等待就绪"
            if waitForHealthChange(expectedHealthy: true, timeout: 6.0) {
                serviceActionMessage = "服务已启动"
            } else {
                serviceActionMessage = "服务未就绪，请查看日志"
            }
            refresh()
            return
        }

        guard startEmbeddedService() else {
            serviceActionMessage = "启动失败，请查看日志"
            refresh()
            return
        }

        if waitForHealthChange(expectedHealthy: true, timeout: 8.0) {
            serviceActionMessage = "服务已启动"
        } else {
            serviceActionMessage = "服务已启动但未就绪"
        }
        refresh()
    }

    @objc private func stopService() {
        serviceActionMessage = "正在停止服务"
        if !isEmbeddedServiceRunning() && !isServiceHealthy() {
            clearPidFile()
            serviceActionMessage = "服务已停止"
            refresh()
            return
        }

        let stopped = stopEmbeddedService(forceAfter: 6.0)
        if stopped {
            serviceActionMessage = "服务已停止"
        } else {
            serviceActionMessage = "服务未完全退出，请查看日志"
        }
        refresh()
    }

    @objc private func restartService() {
        serviceActionMessage = "正在重启服务"
        do {
            try ensureRuntimeLayout()
        } catch {
            serviceActionMessage = "初始化失败：\(error.localizedDescription)"
            refresh()
            return
        }

        _ = stopEmbeddedService(forceAfter: 6.0)
        guard startEmbeddedService() else {
            serviceActionMessage = "重启失败，请查看日志"
            refresh()
            return
        }

        if waitForHealthChange(expectedHealthy: true, timeout: 8.0) {
            serviceActionMessage = "服务已重启"
        } else {
            serviceActionMessage = "服务已启动但未就绪"
        }
        refresh()
    }

    @objc private func openDashboard() {
        NSWorkspace.shared.open(baseURL.appendingPathComponent("management.html"))
    }

    @objc private func openLogs() {
        NSWorkspace.shared.open(logsURL)
    }

    @objc private func openProject() {
        NSWorkspace.shared.open(serviceRoot)
    }

    @objc private func openAbout() {
        showAboutPanel()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func installLatestReleaseAction() {
        guard let latestRelease else {
            serviceActionMessage = "暂未获取到可用更新"
            refresh()
            return
        }
        installRelease(latestRelease)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            let service = try loginAppService()
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        refresh()
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let serviceStatus = self.detectServiceStatus()
            var errorMessage: String?
            var quotaItems: [(String, [String])] = []

            if serviceStatus != .stopped {
                do {
                    let auths = try self.fetchAuthFiles()
                    let codexAuths = auths.files.filter { ($0.provider ?? "").lowercased() == "codex" }
                    for auth in codexAuths {
                        guard let authIndex = auth.auth_index else { continue }
                        do {
                            let quota = try self.fetchQuota(authIndex: authIndex)
                            let email = quota.email ?? auth.email ?? "unknown"
                            let plan = quota.plan_type ?? auth.id_token?.plan_type ?? "-"
                            let p = quota.rate_limit?.primary_window?.used_percent ?? 0
                            let s = quota.rate_limit?.secondary_window?.used_percent ?? 0
                            let pReset = self.resetText(quota.rate_limit?.primary_window?.reset_at)
                            let sReset = self.resetText(quota.rate_limit?.secondary_window?.reset_at)
                            self.notifyIfQuotaLow(
                                email: email,
                                plan: plan,
                                fiveHourPercent: p,
                                fiveHourReset: quota.rate_limit?.primary_window?.reset_at,
                                weeklyPercent: s,
                                weeklyReset: quota.rate_limit?.secondary_window?.reset_at
                            )
                            let lines = [
                                "套餐: \(plan)",
                                "5h  \(self.bar(percent: p))  \(p)%",
                                "5h 重置: \(pReset)",
                                "7d  \(self.bar(percent: s))  \(s)%",
                                "7d 重置: \(sReset)"
                            ]
                            quotaItems.append((email, lines))
                        } catch {
                            let email = auth.email ?? "unknown"
                            quotaItems.append((email, ["额度获取失败"]))
                        }
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }

            DispatchQueue.main.async {
                self.rebuildMenu(serviceStatus: serviceStatus, quotaItems: quotaItems, error: errorMessage)
            }
        }
    }

    private func rebuildMenu(serviceStatus: ServiceStatus, quotaItems: [(String, [String])], error: String?) {
        menu.removeAllItems()
        statusItem.button?.title = ""
        statusItem.button?.image = makeStatusImage(for: serviceStatus)

        let headerTitle: String
        switch serviceStatus {
        case .running:
            headerTitle = "\(appName) · 运行中"
        case .unhealthy:
            headerTitle = "\(appName) · 异常"
        case .stopped:
            headerTitle = "\(appName) · 已停止"
        }
        let header = makeStaticMenuItem(title: headerTitle, symbolName: "gauge.with.dots.needle")
        menu.addItem(header)

        let launchAtLogin = makeActionMenuItem(
            title: "开机启动",
            action: #selector(toggleLaunchAtLogin(_:)),
            symbolName: "power.circle"
        )
        launchAtLogin.state = isLaunchAtLoginEnabled() ? .on : .off
        menu.addItem(launchAtLogin)

        if let loginItemError {
            menu.addItem(makeStaticMenuItem(title: "登录项错误: \(loginItemError)", symbolName: "exclamationmark.triangle"))
        }

        if let serviceActionMessage {
            menu.addItem(makeStaticMenuItem(title: "服务状态: \(serviceActionMessage)", symbolName: "hammer.circle"))
        }

        if let error {
            menu.addItem(makeStaticMenuItem(title: "错误: \(error)", symbolName: "exclamationmark.triangle"))
        } else if quotaItems.isEmpty {
            let title = serviceStatus == .stopped ? "服务未运行" : "没有 Codex 账号"
            let icon = serviceStatus == .stopped ? "pause.circle" : "person.crop.circle.badge.questionmark"
            menu.addItem(makeStaticMenuItem(title: title, symbolName: icon))
        } else {
            let warningCount = quotaItems.reduce(0) { partial, item in
                partial + (hasQuotaWarning(in: item.1) ? 1 : 0)
            }
            let summary = makeStaticMenuItem(title: "账号数: \(quotaItems.count)    告警数: \(warningCount)", symbolName: "person.2")
            if warningCount > 0 {
                summary.attributedTitle = coloredTitle(
                    "账号数: \(quotaItems.count)    告警数: \(warningCount)",
                    color: warningCount >= 2 ? .systemRed : .systemOrange,
                    fontWeight: .medium
                )
            }
            menu.addItem(summary)
            menu.addItem(.separator())

            for (email, details) in quotaItems {
                let item = makeSubmenuMenuItem(title: email, symbolName: "person.crop.circle")
                let sub = NSMenu()
                for line in details {
                    let detail = makeStaticMenuItem(title: line, symbolName: detailSymbolName(for: line))
                    if let color = detailColor(for: line) {
                        detail.attributedTitle = coloredTitle(line, color: color, fontWeight: .regular)
                    }
                    sub.addItem(detail)
                }
                item.submenu = sub
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        menu.addItem(makeActionMenuItem(title: "刷新", action: #selector(refreshAction), keyEquivalent: "r", symbolName: "arrow.clockwise"))

        let dashboard = makeActionMenuItem(title: "打开面板", action: #selector(openDashboard), symbolName: "rectangle.3.group")
        dashboard.isEnabled = serviceStatus == .running || serviceStatus == .unhealthy
        menu.addItem(dashboard)

        menu.addItem(makeActionMenuItem(title: "打开日志", action: #selector(openLogs), symbolName: "doc.text"))
        menu.addItem(makeActionMenuItem(title: "打开数据目录", action: #selector(openProject), symbolName: "folder"))

        let serviceControl = makeSubmenuMenuItem(title: "服务控制", symbolName: "switch.2")
        let serviceMenu = NSMenu()

        let start = makeActionMenuItem(title: "启动服务", action: #selector(startService), symbolName: "play.circle")
        start.isEnabled = serviceStatus == .stopped
        serviceMenu.addItem(start)

        let stop = makeActionMenuItem(title: "停止服务", action: #selector(stopService), symbolName: "stop.circle")
        stop.isEnabled = serviceStatus == .running || serviceStatus == .unhealthy
        serviceMenu.addItem(stop)

        let restart = makeActionMenuItem(title: "重启服务", action: #selector(restartService), symbolName: "arrow.clockwise.circle")
        restart.isEnabled = serviceStatus == .running || serviceStatus == .unhealthy
        serviceMenu.addItem(restart)

        serviceControl.submenu = serviceMenu
        menu.addItem(serviceControl)

        menu.addItem(.separator())
        menu.addItem(makeActionMenuItem(title: "关于 \(appName)", action: #selector(openAbout), symbolName: "info.circle"))

        let quit = makeActionMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q", symbolName: "power")
        quit.target = self
        quit.isEnabled = true
        menu.addItem(quit)
    }

    private func ensureRuntimeLayout() throws {
        try fileManager.createDirectory(at: serviceRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: authsURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: logsURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: runtimeBinaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if !fileManager.fileExists(atPath: runtimeBinaryURL.path) {
            try fileManager.copyItem(at: bundledBinaryURL, to: runtimeBinaryURL)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runtimeBinaryURL.path)
        }

        if !fileManager.fileExists(atPath: runtimeVersionURL.path),
           fileManager.fileExists(atPath: bundledVersionURL.path) {
            try fileManager.copyItem(at: bundledVersionURL, to: runtimeVersionURL)
        }

        if !fileManager.fileExists(atPath: configURL.path) {
            try defaultConfig().write(to: configURL, atomically: true, encoding: .utf8)
        }

        if try fileManager.contentsOfDirectory(atPath: authsURL.path).isEmpty {
            fileManager.createFile(atPath: authsURL.appendingPathComponent(".gitkeep").path, contents: Data())
        }

        if let bundledStaticURL {
            let runtimeStatic = serviceRoot.appendingPathComponent("static", isDirectory: true)
            if !fileManager.fileExists(atPath: runtimeStatic.path) {
                try fileManager.copyItem(at: bundledStaticURL, to: runtimeStatic)
            }
        }
    }

    private func defaultConfig() -> String {
        """
        host: "127.0.0.1"
        port: 8317
        auth-dir: "\(authsURL.path)"
        api-keys:
          - "\(apiKey)"
        debug: false
        remote-management:
          allow-remote: false
          secret-key: "$2a$10$tG0ximORCFiJJSOmGQ.tR.S7L7NSLZd58zFDqkm7chLH/MB8rTQM."
        codex-api-key:
          - api-key: \(apiKey)
            base-url: http://127.0.0.1:8317
            models:
              - name: gpt-5.4-mini
              - name: gpt-5.2
              - name: gpt-5.3-codex
              - name: gpt-5.3-codex-spark
              - name: gpt-5.4
        """
    }

    private func isServiceHealthy() -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 3
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let semaphore = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                ok = true
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return ok
    }

    private func detectServiceStatus() -> ServiceStatus {
        if isServiceHealthy() { return .running }
        if isEmbeddedServiceRunning() { return .unhealthy }
        return .stopped
    }

    private func loadCurrentReleaseMetadata() -> ReleaseMetadata {
        if let data = try? Data(contentsOf: runtimeVersionURL),
           let metadata = try? JSONDecoder().decode(ReleaseMetadata.self, from: data) {
            return metadata
        }

        if let data = try? Data(contentsOf: bundledVersionURL),
           let metadata = try? JSONDecoder().decode(ReleaseMetadata.self, from: data) {
            return metadata
        }

        return ReleaseMetadata(tag: "unknown", commit: "-", assetName: nil, downloadedAt: nil)
    }

    private func saveCurrentReleaseMetadata(_ metadata: ReleaseMetadata) {
        if let data = try? JSONEncoder().encode(metadata) {
            try? data.write(to: runtimeVersionURL)
            currentReleaseMetadata = metadata
        }
    }

    private func checkForReleaseUpdatesIfNeeded(force: Bool) {
        if isCheckingRelease || isUpdatingRelease {
            return
        }
        if !force, let lastReleaseCheckAt, Date().timeIntervalSince(lastReleaseCheckAt) < 21_600 {
            return
        }

        isCheckingRelease = true
        lastReleaseCheckAt = Date()
        rebuildMenu(serviceStatus: detectServiceStatus(), quotaItems: [], error: nil)

        DispatchQueue.global(qos: .utility).async {
            do {
                let release = try self.fetchLatestRelease()
                DispatchQueue.main.async {
                    self.latestRelease = release
                    self.latestReleaseError = nil
                    self.isCheckingRelease = false
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.latestReleaseError = error.localizedDescription
                    self.isCheckingRelease = false
                    self.refresh()
                }
            }
        }
    }

    private func checkForReleaseUpdatesSynchronously() -> String? {
        isCheckingRelease = true
        defer { isCheckingRelease = false }
        lastReleaseCheckAt = Date()
        do {
            let release = try fetchLatestRelease()
            latestRelease = release
            latestReleaseError = nil
            return nil
        } catch {
            latestRelease = nil
            latestReleaseError = error.localizedDescription
            return error.localizedDescription
        }
    }

    private func fetchLatestRelease() throws -> GitHubRelease {
        let url = URL(string: "https://github.com/router-for-me/CLIProxyAPI/releases/latest")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("CPA-menubar", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        var resultError: Error?
        var resultStatus = 0
        var finalURL: URL?

        URLSession.shared.dataTask(with: request) { _, response, error in
            if let http = response as? HTTPURLResponse {
                resultStatus = http.statusCode
                finalURL = http.url
            }
            resultError = error
            semaphore.signal()
        }.resume()
        semaphore.wait()

        if let resultError { throw resultError }
        if resultStatus != 200 {
            throw NSError(domain: appName, code: resultStatus, userInfo: [NSLocalizedDescriptionKey: "release 页面检查失败，HTTP \(resultStatus)"])
        }
        guard let finalURL else {
            throw NSError(domain: appName, code: -1, userInfo: [NSLocalizedDescriptionKey: "未获取到最新 release 页面"])
        }
        let tag = finalURL.lastPathComponent
        guard tag.lowercased().hasPrefix("v") else {
            throw NSError(domain: appName, code: -1, userInfo: [NSLocalizedDescriptionKey: "无法解析最新 release 版本号"])
        }
#if arch(arm64)
        let assetName = "CLIProxyAPI_\(tag.dropFirst())_darwin_arm64.tar.gz"
#else
        let assetName = "CLIProxyAPI_\(tag.dropFirst())_darwin_amd64.tar.gz"
#endif
        return GitHubRelease(
            tag_name: tag,
            html_url: finalURL.absoluteString,
            asset_name: assetName,
            browser_download_url: "https://github.com/router-for-me/CLIProxyAPI/releases/download/\(tag)/\(assetName)"
        )
    }

    private func isReleaseNewer(_ lhs: String, than rhs: String) -> Bool {
        let left = versionComponents(lhs)
        let right = versionComponents(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r {
                return l > r
            }
        }
        return false
    }

    private func versionComponents(_ tag: String) -> [Int] {
        let cleaned = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return cleaned
            .split(separator: ".")
            .map { Int($0) ?? 0 }
    }

    private func installRelease(_ release: GitHubRelease) {
        guard !isUpdatingRelease else { return }
        isUpdatingRelease = true
        serviceActionMessage = "正在更新 CPA 到 \(release.tag_name)"
        refresh()

        DispatchQueue.global(qos: .userInitiated).async {
            let previousMetadata = self.currentReleaseMetadata
            let wasRunning = self.isEmbeddedServiceRunning() || self.isServiceHealthy()

            do {
                try self.ensureRuntimeLayout()
                let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent("cpa-release-\(UUID().uuidString)", isDirectory: true)
                try self.fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? self.fileManager.removeItem(at: tempDir) }

                let assetURL = tempDir.appendingPathComponent(release.asset_name)
                try self.downloadFile(from: release.browser_download_url, to: assetURL)
                let extractedBinary = try self.extractBinary(from: assetURL, into: tempDir)

                let backupBinaryURL = self.runtimeBinaryURL.appendingPathExtension("bak")
                let backupVersionURL = self.runtimeVersionURL.appendingPathExtension("bak")
                try? self.fileManager.removeItem(at: backupBinaryURL)
                try? self.fileManager.removeItem(at: backupVersionURL)
                if self.fileManager.fileExists(atPath: self.runtimeBinaryURL.path) {
                    try self.fileManager.copyItem(at: self.runtimeBinaryURL, to: backupBinaryURL)
                }
                if self.fileManager.fileExists(atPath: self.runtimeVersionURL.path) {
                    try self.fileManager.copyItem(at: self.runtimeVersionURL, to: backupVersionURL)
                }

                _ = self.stopEmbeddedService(forceAfter: 6.0)
                if self.fileManager.fileExists(atPath: self.runtimeBinaryURL.path) {
                    try self.fileManager.removeItem(at: self.runtimeBinaryURL)
                }
                try self.fileManager.copyItem(at: extractedBinary, to: self.runtimeBinaryURL)
                try self.fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: self.runtimeBinaryURL.path)

                let metadata = ReleaseMetadata(
                    tag: release.tag_name,
                    commit: "release",
                    assetName: release.asset_name,
                    downloadedAt: ISO8601DateFormatter().string(from: Date())
                )
                self.saveCurrentReleaseMetadata(metadata)

                if wasRunning {
                    guard self.startEmbeddedService(), self.waitForHealthChange(expectedHealthy: true, timeout: 10.0) else {
                        throw NSError(domain: appName, code: -3, userInfo: [NSLocalizedDescriptionKey: "更新后服务未能正常启动"])
                    }
                }

                DispatchQueue.main.async {
                    self.latestRelease = release
                    self.isUpdatingRelease = false
                    self.serviceActionMessage = "CPA 已更新到 \(release.tag_name)"
                    self.refresh()
                }
            } catch {
                self.restoreRuntimeBinary(previousMetadata: previousMetadata)
                if wasRunning {
                    _ = self.startEmbeddedService()
                    _ = self.waitForHealthChange(expectedHealthy: true, timeout: 8.0)
                }
                DispatchQueue.main.async {
                    self.isUpdatingRelease = false
                    self.serviceActionMessage = "更新失败：\(error.localizedDescription)"
                    self.refresh()
                }
            }
        }
    }

    private func restoreRuntimeBinary(previousMetadata: ReleaseMetadata) {
        let backupBinaryURL = runtimeBinaryURL.appendingPathExtension("bak")
        let backupVersionURL = runtimeVersionURL.appendingPathExtension("bak")
        if fileManager.fileExists(atPath: backupBinaryURL.path) {
            try? fileManager.removeItem(at: runtimeBinaryURL)
            try? fileManager.copyItem(at: backupBinaryURL, to: runtimeBinaryURL)
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runtimeBinaryURL.path)
        }
        if fileManager.fileExists(atPath: backupVersionURL.path) {
            try? fileManager.removeItem(at: runtimeVersionURL)
            try? fileManager.copyItem(at: backupVersionURL, to: runtimeVersionURL)
        } else {
            saveCurrentReleaseMetadata(previousMetadata)
        }
        currentReleaseMetadata = loadCurrentReleaseMetadata()
    }

    private func downloadFile(from string: String, to destination: URL) throws {
        guard let url = URL(string: string) else {
            throw NSError(domain: appName, code: -4, userInfo: [NSLocalizedDescriptionKey: "无效下载地址"])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("CPA-menubar", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        var resultError: Error?
        var resultStatus = 0
        URLSession.shared.downloadTask(with: request) { tempURL, response, error in
            if let http = response as? HTTPURLResponse {
                resultStatus = http.statusCode
            }
            defer { semaphore.signal() }
            if let error {
                resultError = error
                return
            }
            guard let tempURL else {
                resultError = NSError(domain: appName, code: -5, userInfo: [NSLocalizedDescriptionKey: "下载失败"])
                return
            }
            do {
                if self.fileManager.fileExists(atPath: destination.path) {
                    try self.fileManager.removeItem(at: destination)
                }
                try self.fileManager.moveItem(at: tempURL, to: destination)
            } catch {
                resultError = error
            }
        }.resume()
        semaphore.wait()

        if let resultError { throw resultError }
        if resultStatus != 200 {
            throw NSError(domain: appName, code: resultStatus, userInfo: [NSLocalizedDescriptionKey: "下载 release 失败，HTTP \(resultStatus)"])
        }
    }

    private func extractBinary(from archiveURL: URL, into tempDir: URL) throws -> URL {
        let lower = archiveURL.lastPathComponent.lowercased()
        let extractDir = tempDir.appendingPathComponent("extract", isDirectory: true)
        try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)

        if lower.hasSuffix(".zip") {
            _ = runProcess("/usr/bin/unzip", arguments: ["-q", archiveURL.path, "-d", extractDir.path])
        } else if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") {
            _ = runProcess("/usr/bin/tar", arguments: ["-xzf", archiveURL.path, "-C", extractDir.path])
        } else {
            let directBinary = extractDir.appendingPathComponent("cli-proxy-api")
            try fileManager.copyItem(at: archiveURL, to: directBinary)
        }

        if let binary = findBinary(in: extractDir) {
            return binary
        }
        throw NSError(domain: appName, code: -6, userInfo: [NSLocalizedDescriptionKey: "未在 release 资产中找到 cli-proxy-api"])
    }

    private func findBinary(in directory: URL) -> URL? {
        if let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                if url.lastPathComponent == "cli-proxy-api" {
                    return url
                }
            }
        }
        return nil
    }

    private func runProcess(_ launchPath: String, arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private func showAboutPanel() {
        while true {
            let alert = NSAlert()
            alert.messageText = "关于 \(appName)"

            let hasChecked = latestRelease != nil || latestReleaseError != nil
            let hasUpdate = latestRelease.map { isReleaseNewer($0.tag_name, than: currentReleaseMetadata.tag) } ?? false

            var lines = [
                "内置 CPA 版本：\(currentReleaseMetadata.tag)",
                "网站：https://CodeinCD.com"
            ]

            if let latestRelease, hasUpdate {
                lines.insert("发现新版本：\(latestRelease.tag_name)", at: 1)
                alert.addButton(withTitle: "更新到 \(latestRelease.tag_name)")
            } else if let latestRelease, hasChecked {
                lines.insert("已是最新版本：\(latestRelease.tag_name)", at: 1)
            } else if let latestReleaseError, hasChecked {
                lines.insert("检查更新失败：\(latestReleaseError)", at: 1)
            }

            alert.addButton(withTitle: "检查更新")
            alert.addButton(withTitle: "打开网站")
            alert.addButton(withTitle: "关闭")
            alert.informativeText = lines.joined(separator: "\n")

            let response = alert.runModal()
            var buttonIndex = 1

            if let latestRelease, hasUpdate {
                if response == .alertFirstButtonReturn {
                    installRelease(latestRelease)
                    return
                }
                buttonIndex += 1
            }

            let checkResponse: NSApplication.ModalResponse = buttonIndex == 1 ? .alertFirstButtonReturn : .alertSecondButtonReturn
            if response == checkResponse {
                _ = checkForReleaseUpdatesSynchronously()
                continue
            }

            buttonIndex += 1
            let websiteResponse: NSApplication.ModalResponse
            switch buttonIndex {
            case 2:
                websiteResponse = .alertSecondButtonReturn
            case 3:
                websiteResponse = .alertThirdButtonReturn
            default:
                websiteResponse = .alertThirdButtonReturn
            }
            if response == websiteResponse {
                NSWorkspace.shared.open(aboutURL)
            }
            return
        }
    }

    private func makeStatusImage(for status: ServiceStatus) -> NSImage? {
        let url: URL
        let tintedColor: NSColor?
        switch status {
        case .running:
            url = statusIconFillURL
            tintedColor = nil
        case .unhealthy:
            url = statusIconFillURL
            tintedColor = .systemOrange
        case .stopped:
            url = statusIconLineURL
            tintedColor = nil
        }
        return loadStatusImage(from: url, tinted: tintedColor)
    }

    private func loadStatusImage(from url: URL, tinted color: NSColor?) -> NSImage? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = false

        guard let color else { return image }

        let tinted = NSImage(size: image.size)
        tinted.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect)
        color.withAlphaComponent(0.75).set()
        rect.fill(using: .sourceAtop)
        tinted.unlockFocus()
        tinted.isTemplate = false
        return tinted
    }

    private func makeActionMenuItem(
        title: String,
        action: Selector,
        keyEquivalent: String = "",
        symbolName: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.isEnabled = true
        if let symbolName {
            item.image = makeMenuIcon(systemName: symbolName)
        }
        return item
    }

    private func makeStaticMenuItem(title: String, symbolName: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if let symbolName {
            item.image = makeMenuIcon(systemName: symbolName)
        }
        return item
    }

    private func makeSubmenuMenuItem(title: String, symbolName: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = true
        if let symbolName {
            item.image = makeMenuIcon(systemName: symbolName)
        }
        return item
    }

    private func makeMenuIcon(systemName: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func coloredTitle(_ title: String, color: NSColor, fontWeight: NSFont.Weight) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 13, weight: fontWeight)
        return NSAttributedString(string: title, attributes: [
            .foregroundColor: color,
            .font: font
        ])
    }

    private func detailSymbolName(for line: String) -> String {
        let lower = line.lowercased()
        if lower.contains("套餐") || lower.contains("plan") { return "tag" }
        if lower.contains("重置") || lower.contains("reset") { return "clock" }
        if lower.contains("5h") || lower.contains("7d") { return "chart.bar" }
        if lower.contains("额度") || lower.contains("quota") { return "exclamationmark.triangle" }
        return "circle"
    }

    private func detailColor(for line: String) -> NSColor? {
        let lower = line.lowercased()
        guard lower.contains("5h") || lower.contains("7d") else { return nil }
        guard let percent = extractPercent(from: line) else { return nil }
        return riskColor(forPercent: percent)
    }

    private func extractPercent(from line: String) -> Int? {
        for part in line.split(separator: " ") {
            let token = part.replacingOccurrences(of: "%", with: "")
            if let value = Int(token) {
                return value
            }
        }
        return nil
    }

    private func riskColor(forPercent percent: Int) -> NSColor {
        switch percent {
        case 90...100:
            return .systemRed
        case 70..<90:
            return .systemOrange
        case 40..<70:
            return .systemYellow
        default:
            return .systemGreen
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notifyIfQuotaLow(
        email: String,
        plan: String,
        fiveHourPercent: Int,
        fiveHourReset: Int?,
        weeklyPercent: Int,
        weeklyReset: Int?
    ) {
        maybeSendQuotaNotification(email: email, plan: plan, label: "5小时", percent: fiveHourPercent, resetAt: fiveHourReset)
        maybeSendQuotaNotification(email: email, plan: plan, label: "7天", percent: weeklyPercent, resetAt: weeklyReset)
    }

    private func maybeSendQuotaNotification(
        email: String,
        plan: String,
        label: String,
        percent: Int,
        resetAt: Int?
    ) {
        guard percent >= 90 else { return }
        let resetToken = String(resetAt ?? 0)
        let defaultsKey = "quota-notified-\(email)-\(label)-\(resetToken)"
        if UserDefaults.standard.bool(forKey: defaultsKey) {
            return
        }

        let remaining = max(0, 100 - percent)
        let content = UNMutableNotificationContent()
        content.title = "CPA menubar 额度提醒"
        content.body = "\(email) 的\(label)额度仅剩 \(remaining)%（套餐：\(plan)）"
        content.sound = .default

        let request = UNNotificationRequest(identifier: defaultsKey, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        UserDefaults.standard.set(true, forKey: defaultsKey)
    }

    private func bar(percent: Int) -> String {
        let clamped = max(0, min(100, percent))
        let total = 8
        let filled = Int(round((Double(clamped) / 100.0) * Double(total)))
        return String(repeating: "█", count: filled) + String(repeating: "░", count: total - filled)
    }

    private func resetText(_ timestamp: Int?) -> String {
        guard let timestamp else { return "-" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func hasQuotaWarning(in lines: [String]) -> Bool {
        for line in lines {
            for part in line.split(separator: " ") {
                let token = part.replacingOccurrences(of: "%", with: "")
                if let value = Int(token), value >= 60 {
                    return true
                }
            }
        }
        return false
    }

    private func loginAppService() throws -> SMAppService {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp
        }
        throw NSError(
            domain: appName,
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "开机启动需要 macOS 13 或更高版本。"]
        )
    }

    private func isLaunchAtLoginEnabled() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        guard let service = try? loginAppService() else { return false }
        return service.status == .enabled
    }

    private func isEmbeddedServiceRunning() -> Bool {
        guard let pid = readPid(), pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    @discardableResult
    private func startEmbeddedService() -> Bool {
        do {
            try ensureRuntimeLayout()
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runtimeBinaryURL.path)

            let stdoutHandle = try FileHandle(forWritingTo: ensureLogFile(at: stdoutLogURL))
            let stderrHandle = try FileHandle(forWritingTo: ensureLogFile(at: stderrLogURL))
            try stdoutHandle.seekToEnd()
            try stderrHandle.seekToEnd()

            let process = Process()
            process.executableURL = runtimeBinaryURL
            process.arguments = ["--config", configURL.path]
            process.currentDirectoryURL = serviceRoot
            process.standardOutput = stdoutHandle
            process.standardError = stderrHandle
            try process.run()
            serviceProcess = process
            writePid(process.processIdentifier)
            return true
        } catch {
            appendErrorLog("start error: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    private func stopEmbeddedService(forceAfter timeout: TimeInterval) -> Bool {
        guard let pid = readPid() else {
            serviceProcess = nil
            return !isServiceHealthy()
        }

        _ = kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if kill(pid, 0) != 0 {
                clearPidFile()
                serviceProcess = nil
                return !isServiceHealthy()
            }
            Thread.sleep(forTimeInterval: 0.25)
        }

        _ = kill(pid, SIGKILL)
        Thread.sleep(forTimeInterval: 0.5)
        let stopped = kill(pid, 0) != 0 && !isServiceHealthy()
        if stopped {
            clearPidFile()
            serviceProcess = nil
        }
        return stopped
    }

    private func waitForHealthChange(expectedHealthy: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isServiceHealthy() == expectedHealthy {
                return true
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return isServiceHealthy() == expectedHealthy
    }

    private func fetchAuthFiles() throws -> AuthFilesResponse {
        let url = baseURL.appendingPathComponent("v0/management/auth-files")
        let data = try get(url: url)
        return try JSONDecoder().decode(AuthFilesResponse.self, from: data)
    }

    private func fetchQuota(authIndex: String) throws -> QuotaPayload {
        let url = baseURL.appendingPathComponent("v0/management/api-call")
        let payload: [String: Any] = [
            "auth_index": authIndex,
            "method": "GET",
            "url": "https://chatgpt.com/backend-api/wham/usage",
            "header": [
                "Authorization": "Bearer $TOKEN$",
                "Content-Type": "application/json",
                "User-Agent": "codex_cli_rs/0.76.0 (Debian 13.0.0; x86_64) WindowsTerminal"
            ]
        ]
        let data = try post(url: url, payload: payload)
        let response = try JSONDecoder().decode(APICallResponse.self, from: data)
        guard response.status_code == 200 else {
            throw NSError(domain: "CLIProxyStatusBar", code: response.status_code, userInfo: [NSLocalizedDescriptionKey: "quota request failed"])
        }
        return try JSONDecoder().decode(QuotaPayload.self, from: Data(response.body.utf8))
    }

    private func get(url: URL) throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 5
        let semaphore = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultError: Error?
        URLSession.shared.dataTask(with: request) { data, _, error in
            resultData = data
            resultError = error
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if let resultError { throw resultError }
        return resultData ?? Data()
    }

    private func post(url: URL, payload: [String: Any]) throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 10
        let semaphore = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultError: Error?
        URLSession.shared.dataTask(with: request) { data, _, error in
            resultData = data
            resultError = error
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if let resultError { throw resultError }
        return resultData ?? Data()
    }

    private func readPid() -> pid_t? {
        guard let content = try? String(contentsOf: pidFileURL, encoding: .utf8) else { return nil }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int32(trimmed), value > 0 else { return nil }
        return value
    }

    private func writePid(_ pid: pid_t) {
        try? "\(pid)\n".write(to: pidFileURL, atomically: true, encoding: .utf8)
    }

    private func clearPidFile() {
        try? fileManager.removeItem(at: pidFileURL)
    }

    private func ensureLogFile(at url: URL) throws -> URL {
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: Data())
        }
        return url
    }

    private func appendErrorLog(_ message: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        if fileManager.fileExists(atPath: stderrLogURL.path),
           let handle = try? FileHandle(forWritingTo: stderrLogURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
