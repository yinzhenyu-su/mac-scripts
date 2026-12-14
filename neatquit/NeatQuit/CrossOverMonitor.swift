import AppKit
import ApplicationServices
import OSLog

/// CrossOver 的安装判定与身份识别。
///
/// CrossOver 把每个 Windows 程序包进一个原生宿主 App：
/// `~/Applications/CrossOver/<bottle>/<程序>.app`（`Menu Helper`），Bundle ID 形如
/// `com.codeweavers.CrossOverHelper.<bottle 指纹>.<程序指纹>`。可见窗口归宿主进程所有，
/// 真正的 wine 进程（steam.exe / steamwebhelper.exe…）只有 500×500 的隐藏消息窗口。
enum CrossOver {
    static let bundleIdentifier = "com.codeweavers.CrossOver"
    static let helperBundleIdentifierPrefix = "com.codeweavers.CrossOverHelper."
    /// LaunchServices 偶尔索引不到刚移动过的 CrossOver.app，退回常见安装位置。
    static let knownApplicationPaths = ["/Applications/CrossOver.app", "~/Applications/CrossOver.app"]

    static func isInstalled(workspace: NSWorkspace = .shared, fileManager: FileManager = .default) -> Bool {
        if workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil { return true }
        return knownApplicationPaths.contains {
            fileManager.fileExists(atPath: ($0 as NSString).expandingTildeInPath)
        }
    }

    static func isHelperBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasPrefix(helperBundleIdentifierPrefix) == true
    }

    static func isHostApplication(_ application: NSRunningApplication) -> Bool {
        isHelperBundleIdentifier(application.bundleIdentifier)
    }

    /// 启动器名：`…/Steam.app` → `Steam`，和 wine 进程环境变量里的
    /// `CX_LAUNCHER_BUNDLE_NAME` 一致，用它把宿主窗口和一组 wine 进程对上。
    static func launcherName(for application: NSRunningApplication) -> String? {
        let name = application.bundleURL?.deletingPathExtension().lastPathComponent
            ?? application.localizedName
        guard let name, !name.isEmpty else { return nil }
        return name
    }
}

/// 从 Core Graphics 的窗口列表里挑出某个进程「真正的应用窗口」。
///
/// Wine 进程固定带一个 500×500 的隐藏消息窗口，宿主 App 还挂着菜单栏条（高 30/39）；
/// 这些都会混进窗口列表，必须按「尺寸 + 排除隐藏消息窗」筛掉，否则关窗后计数永远不为零。
/// 窗口层级不参与判断：CrossOver 的全屏大屏模式窗口在 layer 26，普通窗口在 layer 0。
enum CrossOverWindowFilter {
    static let minimumAppWindowSize = CGSize(width: 200, height: 150)

    /// Wine 给每个进程挂的隐藏消息窗口的尺寸。
    static let hiddenMessageWindowSize = CGSize(width: 500, height: 500)

    static func appWindowCount(in windows: [[String: Any]], pid: pid_t) -> Int {
        windows.filter { isAppWindow($0, pid: pid) }.count
    }

    /// 真正「看得见」的应用窗口数。退出大屏模式后 CrossOver 会留下一个隐藏的
    /// 大屏窗口仍在窗口列表里，只靠存在性判断会漏掉关窗。
    static func visibleAppWindowCount(in windows: [[String: Any]], pid: pid_t) -> Int {
        windows.filter {
            isAppWindow($0, pid: pid) && (($0[kCGWindowIsOnscreen as String] as? Bool) == true)
        }.count
    }

    /// 判定「窗口是否还存在」，不看它是否可见。
    ///
    /// 全屏窗口（Steam 的大屏模式、别的 Space 里的全屏窗口）在窗口服务器里是
    /// `onscreen = false`，用「可见性」判死会把它们当成关窗。真正关窗时窗口会从列表里消失。
    static func isAppWindow(_ window: [String: Any], pid: pid_t) -> Bool {
        // 不看窗口层级：Steam 的大屏模式窗口挂在 layer 26，不是 0。
        guard (window[kCGWindowOwnerPID as String] as? Int) == Int(pid),
              (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let bounds = window[kCGWindowBounds as String] as? [String: NSNumber],
              let width = bounds["Width"]?.doubleValue,
              let height = bounds["Height"]?.doubleValue else { return false }
        guard width >= minimumAppWindowSize.width, height >= minimumAppWindowSize.height else { return false }

        // 隐藏消息窗口永远在列表里，必须单独排除，否则关窗后计数永远不为零。
        let isOnscreen = (window[kCGWindowIsOnscreen as String] as? Bool) == true
        if !isOnscreen,
           width == hiddenMessageWindowSize.width,
           height == hiddenMessageWindowSize.height {
            return false
        }
        return true
    }
}

/// 关窗判定：窗口计数会抖（重绘、换 Space、切模式），所以要连续三次空采样才认。
struct CrossOverCloseTracker {
    /// 连续三次空采样（约 1.5 秒）才动作：窗口重建、切模式都可能短暂出现零窗口。
    static let requiredEmptySamples = 3

    private(set) var sawWindow = false
    private(set) var emptySampleCount = 0

    /// 返回 true 表示「这个宿主 App 的最后一个窗口刚刚关掉」，同一个窗口周期只报一次。
    mutating func observe(windowCount: Int) -> Bool {
        if windowCount > 0 {
            sawWindow = true
            emptySampleCount = 0
            return false
        }
        // 从没见过窗口的宿主（后台启动、先建进程后建窗）不参与判定。
        guard sawWindow else { return false }
        emptySampleCount += 1
        guard emptySampleCount >= Self.requiredEmptySamples else { return false }
        sawWindow = false
        emptySampleCount = 0
        return true
    }
}

/// CrossOver 应用的关窗监视。
///
/// Wine 窗口没有 macOS 原生的关闭按钮，AX 树是空壳（subrole 是 AXUnknown、没有
/// AXCloseButton），既有的「点红点 / ⌘W」两种检测都覆盖不到，只能轮询窗口数。
/// 为了避免常驻轮询，只在确实有 CrossOver 宿主进程运行时才开定时器。
@MainActor
final class CrossOverMonitor {
    /// 0.5 秒足够跟上关窗动作，也不会造成明显的空闲唤醒。
    static let pollInterval: TimeInterval = 0.5

    private struct TrackedHost {
        var tracker = CrossOverCloseTracker()
        let launcherName: String?
    }

    private let logger = Logger(subsystem: "fun.bgm.neatquit", category: "CrossOver")
    private let windows: () -> [[String: Any]]
    private let isInstalled: () -> Bool
    private let terminate: (String, pid_t?) -> Void
    private var timer: Timer?
    private var hosts: [pid_t: TrackedHost] = [:]
    private var observers: [NSObjectProtocol] = []
    private var policy = RulePolicy.default
    private var started = false

    var isRunning: Bool { timer != nil }

    init(windows: @escaping () -> [[String: Any]] = CrossOverMonitor.windowList,
         isInstalled: @escaping () -> Bool = { CrossOver.isInstalled() },
         terminate: @escaping (String, pid_t?) -> Void = { launcherName, helperPID in
             DispatchQueue.global(qos: .utility).async {
                 WineProcessTree.terminate(launcherName: launcherName, helperPID: helperPID)
             }
         }) {
        self.windows = windows
        self.isInstalled = isInstalled
        self.terminate = terminate
    }

    func updatePolicy(_ policy: RulePolicy) {
        self.policy = policy
    }

    /// 没装 CrossOver 就什么都不做：不装观察者、不起定时器。
    func start() {
        guard !started else { return }
        started = true
        observeWorkspace()
        refresh()
    }

    func stop() {
        started = false
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
        stopTimer()
        hosts.removeAll()
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    /// 有宿主进程才开定时器；最后一个宿主退出后立刻停掉，恢复空闲。
    private func refresh() {
        guard started, isInstalled() else {
            stopTimer()
            hosts.removeAll()
            return
        }
        if hostApplications().isEmpty {
            stopTimer()
            hosts.removeAll()
        } else if timer == nil {
            let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func hostApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter(CrossOver.isHostApplication)
    }

    private func tick() {
        let running = hostApplications()
        guard !running.isEmpty else {
            stopTimer()
            hosts.removeAll()
            return
        }

        let snapshot = windows()
        var alive: Set<pid_t> = []
        for host in running {
            let pid = host.processIdentifier
            alive.insert(pid)

            var tracked = hosts[pid] ?? TrackedHost(launcherName: CrossOver.launcherName(for: host))
            let windowCount = windowCount(for: host, snapshot: snapshot)
            let closed = tracked.tracker.observe(windowCount: windowCount)
            hosts[pid] = tracked

            if closed {
                quit(host, launcherName: tracked.launcherName, reason: "windowClosed")
            }
        }

        // 宿主比三次采样更短命：CrossOver 的宿主 App 在窗口关掉后会自己退出（约 1 秒），
        // 常赶在判定之前。这时只要这个 App 的 wine 进程还在，就按关窗处理。
        for (pid, tracked) in hosts where !alive.contains(pid) {
            guard tracked.tracker.sawWindow, let launcherName = tracked.launcherName else { continue }
            guard policyAllowsQuit(bundleID: nil, applicationName: launcherName) else { continue }
            logger.info("quit requested: source=crossover reason=hostExited launcher=\(launcherName, privacy: .public)")
            terminate(launcherName, nil)
        }

        hosts = hosts.filter { alive.contains($0.key) }
    }

    /// 这个宿主还有没有「在用的窗口」。
    ///
    /// 先看 Core Graphics 里有没有可见窗口；没有可见窗口时才问辅助功能——
    /// 全屏大屏模式、最小化、别的 Space 里的窗口都不可见，但 AX 里仍然在。
    /// 反过来，退出大屏模式后残留的隐藏大屏窗口只在 Core Graphics 里，AX 里没有，
    /// 所以 AX 说没有窗口、CG 也没有可见窗口时才是真的关窗。
    private func windowCount(for host: NSRunningApplication, snapshot: [[String: Any]]) -> Int {
        let pid = host.processIdentifier
        if CrossOverWindowFilter.visibleAppWindowCount(in: snapshot, pid: pid) > 0 { return 1 }
        if let axCount = axWindowCount(pid: pid) { return axCount > 0 ? 1 : 0 }
        // 没有辅助功能授权时退回窗口列表里的存在性，宁可漏判也不误杀。
        return CrossOverWindowFilter.appWindowCount(in: snapshot, pid: pid) > 0 ? 1 : 0
    }

    /// 宿主进程的 AX 窗口列表。必须按 `[Any]` 取再逐项转换：
    /// 空数组直接转 `[AXUIElement]` 会失败，而「没有窗口」正是最关键的取值。
    private func axWindows(pid: pid_t) -> [AXUIElement]? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let raw = value as? [Any] else { return nil }
        return raw.map { unsafeBitCast($0 as AnyObject, to: AXUIElement.self) }
    }

    private func axWindowCount(pid: pid_t) -> Int? {
        axWindows(pid: pid)?.count
    }

    private func quit(_ host: NSRunningApplication, launcherName: String?, reason: String) {
        let pid = host.processIdentifier
        let name = host.localizedName ?? host.bundleIdentifier ?? "-"

        // ⌘H 隐藏整个 App 不算关窗。
        guard !host.isHidden else {
            logger.info("close ignored: source=crossover reason=hidden pid=\(pid, privacy: .public)")
            return
        }
        guard policyAllowsQuit(bundleID: host.bundleIdentifier, applicationName: host.localizedName) else {
            logger.info("close ignored: source=crossover reason=rule pid=\(pid, privacy: .public) name=\(name, privacy: .public)")
            return
        }
        // Dock 最小化的窗口也看不见，但它是「还在」，不能当成关窗。
        guard !hasMinimizedWindow(pid: pid) else {
            logger.info("close ignored: source=crossover reason=minimized pid=\(pid, privacy: .public)")
            return
        }
        guard let launcherName else {
            logger.info("close ignored: source=crossover reason=unknownLauncher pid=\(pid, privacy: .public)")
            return
        }

        logger.info("quit requested: source=crossover reason=\(reason, privacy: .public) pid=\(pid, privacy: .public) name=\(name, privacy: .public)")
        terminate(launcherName, pid)
    }

    private func policyAllowsQuit(bundleID: String?, applicationName: String?) -> Bool {
        CloseDecision.action(
            bundleID: bundleID,
            applicationName: applicationName,
            isStandardWindow: true,
            standardWindowCount: 1,
            policy: policy
        ) == .quit
    }

    /// 第二道保险：宿主窗口被最小化时 AX 会给出 `AXMinimized = true`。
    /// 正常情况下最小化窗口仍在窗口列表里，本函数只是兜住「最小化同时把窗口藏起来」的实现。
    private func hasMinimizedWindow(pid: pid_t) -> Bool {
        guard let windows = axWindows(pid: pid) else { return false }
        return windows.contains { window in
            AXUIElementSetMessagingTimeout(window, 0.15)
            let minimized: Bool? = attribute(kAXMinimizedAttribute, from: window)
            return minimized == true
        }
    }

    private func attribute<T>(_ name: String, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// 关窗判定看窗口「是否还存在」，不看是否可见：全屏大屏模式、别的 Space 里的窗口
    /// 都是不可见但仍存在，真正关窗（或退到托盘销毁窗口）时才会从列表里消失。
    nonisolated static func windowList() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }
}
