import AppKit
import Foundation

// MARK: - 常量定义
let bundleIdentifier = "com.grokbuild.proxy"
let defaultPort = 18082
let launchAgentFileName = "\(bundleIdentifier).launcher.plist"

// MARK: - 路径辅助
struct AppPaths {
    static var homeDir: URL {
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var appSupportDir: URL {
        let dir = homeDir.appendingPathComponent("Library/Application Support/grokbuild-proxy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var logDir: URL {
        let dir = homeDir.appendingPathComponent("Library/Logs/grokbuild-proxy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var configFile: URL {
        return appSupportDir.appendingPathComponent("config.yaml")
    }

    static var logFile: URL {
        return logDir.appendingPathComponent("app.log")
    }

    static var launchAgentFile: URL {
        let dir = homeDir.appendingPathComponent("Library/LaunchAgents")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(launchAgentFileName)
    }

    static var proxyExecutable: URL? {
        let inBundle = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/grokbuild-proxy")
        if FileManager.default.isExecutableFile(atPath: inBundle.path) {
            return inBundle
        }
        let inCurrent = URL(fileURLWithPath: "bin/grokbuild-proxy")
        if FileManager.default.isExecutableFile(atPath: inCurrent.path) {
            return inCurrent
        }
        return nil
    }
}

// MARK: - 配置与自启动管理
class LaunchManager {
    static var isAutoStartEnabled: Bool {
        return FileManager.default.fileExists(atPath: AppPaths.launchAgentFile.path)
    }

    static func setAutoStart(enabled: Bool) {
        let plistURL = AppPaths.launchAgentFile
        if enabled {
            let appPath = Bundle.main.bundleURL.path
            let plistContent: [String: Any] = [
                "Label": bundleIdentifier,
                "ProgramArguments": ["/usr/bin/open", "-a", appPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plistContent, format: .xml, options: 0) {
                try? data.write(to: plistURL)
            }
        } else {
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    static func ensureConfig() {
        if !FileManager.default.fileExists(atPath: AppPaths.configFile.path) {
            if let defaultTemplate = Bundle.main.url(forResource: "config.default", withExtension: "yaml"),
               let data = try? Data(contentsOf: defaultTemplate) {
                try? data.write(to: AppPaths.configFile)
            } else {
                let initialYAML = """
listen: "127.0.0.1:18082"
allow_public_listen: false
admin_trusted_hosts: []
data_dir: "./data"
api_key: ""
admin_key: ""
upstream:
  base_url: "https://cli-chat-proxy.grok.com/v1"
  client_version: "1.0.13"
  client_identifier: "grok-pager"
  user_agent: "grok-pager/1.0.13 grok-shell/1.0.13 (linux; x86_64)"
  token_auth: "xai-grok-cli"
oauth:
  issuer: "https://auth.x.ai"
  client_id: "b1a00492-073a-47ea-816f-4c329264a828"
  scope: "openid profile email offline_access grok-cli:access api:access"
  callback_addr: "127.0.0.1:56122"
chat_backend: "responses"
anthropic:
  enabled: true
  model_aliases:
    claude-sonnet-4: grok-4.5
    claude-sonnet-4-0: grok-4.5
    claude-sonnet-4-6: grok-4.5
    claude-sonnet-5: grok-4.5
    claude-opus-4: grok-4.5
    claude-opus-4-6: grok-4.5
    claude-opus-4-7: grok-4.5
    claude-opus-4-8: grok-4.5
    claude-haiku-4: grok-composer-2.5-fast
    claude-haiku-4-5: grok-composer-2.5-fast
    sonnet: grok-4.5
    opus: grok-4.5
    haiku: grok-composer-2.5-fast
  passthrough_prefixes: ["grok-"]
  strip_unknown_betas: true
  count_tokens: false
lb:
  strategy: "priority_rr"
  sticky_ttl_sec: 3600
  refresh_skew_sec: 180
  cooldown:
    base_sec: 300
    max_sec: 3600
proxy:
  mode: environment
  url: ""
sso_converter:
  enabled: false
  endpoint: "http://127.0.0.1:18090"
limits:
  max_body_bytes: 20971520
  request_timeout_sec: 600
  max_concurrent: 64
logging:
  level: info
"""
                try? initialYAML.write(to: AppPaths.configFile, atomically: true, encoding: .utf8)
            }
        }
    }
}

// MARK: - 代理核心子进程管理
class ProxyProcessController {
    static let shared = ProxyProcessController()
    private var process: Process?
    private var logFileHandle: FileHandle?
    private(set) var isRunning: Bool = false
    var onStatusChanged: ((Bool) -> Void)?

    func start() {
        guard let binary = AppPaths.proxyExecutable else {
            NSLog("GrokBuildProxy: 未找到可执行文件")
            return
        }

        LaunchManager.ensureConfig()
        stop()

        let proc = Process()
        proc.executableURL = binary
        proc.currentDirectoryURL = AppPaths.appSupportDir
        proc.arguments = ["-config", AppPaths.configFile.path]

        var env = ProcessInfo.processInfo.environment
        env["LISTEN"] = "127.0.0.1:18082"
        proc.environment = env

        if !FileManager.default.fileExists(atPath: AppPaths.logFile.path) {
            FileManager.default.createFile(atPath: AppPaths.logFile.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: AppPaths.logFile) {
            handle.seekToEndOfFile()
            proc.standardOutput = handle
            proc.standardError = handle
            self.logFileHandle = handle
        }

        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                self?.isRunning = false
                self?.onStatusChanged?(false)
                NSLog("GrokBuildProxy: 进程退出，状态码: \(p.terminationStatus)")
            }
        }

        do {
            try proc.run()
            self.process = proc
            self.isRunning = true
            self.onStatusChanged?(true)
            NSLog("GrokBuildProxy: 进程已启动，PID: \(proc.processIdentifier)")
        } catch {
            NSLog("GrokBuildProxy: 启动失败: \(error)")
        }
    }

    func stop() {
        if let p = process, p.isRunning {
            p.terminate()
            p.waitUntilExit()
        }
        process = nil
        try? logFileHandle?.close()
        logFileHandle = nil
        isRunning = false
        onStatusChanged?(false)
    }

    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.start()
        }
    }
}

// MARK: - 矢量状态栏图标生成（黄色闪电）
func createStatusBarIcon() -> NSImage {
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
        let path = NSBezierPath()
        // 绘制一道优雅锋利的黄色闪电
        path.move(to: NSPoint(x: 10.5, y: 17.0))
        path.line(to: NSPoint(x: 4.0, y: 9.5))
        path.line(to: NSPoint(x: 8.5, y: 9.5))
        path.line(to: NSPoint(x: 7.0, y: 1.0))
        path.line(to: NSPoint(x: 14.0, y: 8.5))
        path.line(to: NSPoint(x: 9.5, y: 8.5))
        path.close()

        // 黄色填充
        NSColor(red: 1.0, green: 0.82, blue: 0.0, alpha: 1.0).setFill()
        path.fill()

        // 深色描边，增加层次感
        NSColor(red: 0.6, green: 0.45, blue: 0.0, alpha: 0.6).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        return true
    }
    // 不设置 isTemplate，保持黄色不被系统覆盖
    image.isTemplate = false
    return image
}

// MARK: - 菜单栏应用 Delegate
class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var autoStartMenuItem: NSMenuItem!
    private var healthCheckTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 创建系统状态栏项目（必须在主线程强持有）
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true

        if let button = statusItem.button {
            button.image = createStatusBarIcon()
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "GrokBuild Proxy (127.0.0.1:18082)"
        }

        setupMenu()

        ProxyProcessController.shared.onStatusChanged = { [weak self] running in
            self?.updateStatusDisplay(running: running)
        }

        // 启动后台代理进程
        ProxyProcessController.shared.start()

        // 探活健康检查
        healthCheckTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.checkHealth()
        }
        checkHealth()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProxyProcessController.shared.stop()
    }

    private func setupMenu() {
        let menu = NSMenu()

        // 1. 状态显示
        statusMenuItem = NSMenuItem(title: "🟢 服务运行中 (127.0.0.1:18082)", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(NSMenuItem.separator())

        // 2. 快捷操作
        let openAdmin = NSMenuItem(title: "🌐 打开管理后台", action: #selector(openAdminWeb), keyEquivalent: "o")
        openAdmin.target = self
        menu.addItem(openAdmin)

        let copyGateway = NSMenuItem(title: "📋 复制 Gateway 地址 (127.0.0.1:18082)", action: #selector(copyGatewayURL), keyEquivalent: "c")
        copyGateway.target = self
        menu.addItem(copyGateway)

        menu.addItem(NSMenuItem.separator())

        // 3. 配置与日志
        let openFolder = NSMenuItem(title: "📁 打开配置与数据目录", action: #selector(openDataFolder), keyEquivalent: "")
        openFolder.target = self
        menu.addItem(openFolder)

        let viewLog = NSMenuItem(title: "📜 查看运行日志", action: #selector(openLogs), keyEquivalent: "")
        viewLog.target = self
        menu.addItem(viewLog)

        menu.addItem(NSMenuItem.separator())

        // 4. 重启与自启
        let restartItem = NSMenuItem(title: "🔄 重启代理服务", action: #selector(restartProxy), keyEquivalent: "r")
        restartItem.target = self
        menu.addItem(restartItem)

        autoStartMenuItem = NSMenuItem(title: "🚀 开机自动启动", action: #selector(toggleAutoStart), keyEquivalent: "")
        autoStartMenuItem.target = self
        autoStartMenuItem.state = LaunchManager.isAutoStartEnabled ? .on : .off
        menu.addItem(autoStartMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 5. 退出
        let quitItem = NSMenuItem(title: "🚪 退出 GrokBuild Proxy", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func updateStatusDisplay(running: Bool) {
        if running {
            statusMenuItem.title = "🟢 服务运行中 (端口: 18082)"
            statusItem.button?.appearsDisabled = false
        } else {
            statusMenuItem.title = "🔴 服务已停止"
            statusItem.button?.appearsDisabled = true
        }
    }

    private func checkHealth() {
        guard let url = URL(string: "http://127.0.0.1:18082/healthz") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        let task = URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            DispatchQueue.main.async {
                if let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200 {
                    self?.updateStatusDisplay(running: true)
                } else {
                    if ProxyProcessController.shared.isRunning == false {
                        self?.updateStatusDisplay(running: false)
                    }
                }
            }
        }
        task.resume()
    }

    @objc private func openAdminWeb() {
        if let url = URL(string: "http://127.0.0.1:18082/admin") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyGatewayURL() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("http://127.0.0.1:18082", forType: .string)

        let alert = NSAlert()
        alert.messageText = "已复制 Gateway 地址"
        alert.informativeText = "http://127.0.0.1:18082 已复制到剪贴板。"
        alert.alertStyle = .informational
        alert.runModal()
    }

    @objc private func openDataFolder() {
        NSWorkspace.shared.open(AppPaths.appSupportDir)
    }

    @objc private func openLogs() {
        if FileManager.default.fileExists(atPath: AppPaths.logFile.path) {
            NSWorkspace.shared.open(AppPaths.logFile)
        } else {
            NSWorkspace.shared.open(AppPaths.logDir)
        }
    }

    @objc private func restartProxy() {
        ProxyProcessController.shared.restart()
    }

    @objc private func toggleAutoStart() {
        let newState = !LaunchManager.isAutoStartEnabled
        LaunchManager.setAutoStart(enabled: newState)
        autoStartMenuItem.state = newState ? .on : .off
    }

    @objc private func quitApp() {
        ProxyProcessController.shared.stop()
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - 单实例检查与启动
let currentPID = ProcessInfo.processInfo.processIdentifier
let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
for app in runningApps {
    if app.processIdentifier != currentPID {
        NSLog("GrokBuildProxy: 已有正在运行的实例 (PID: \(app.processIdentifier))，当前实例退出")
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let strongDelegate = AppDelegate()
app.delegate = strongDelegate
app.run()
