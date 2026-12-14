import AppKit
import ApplicationServices
import OSLog

/// CrossOver 的安装判定与身份识别。
///
/// CrossOver 把每个 Windows 程序包进一个原生宿主 App：
/// `~/Applications/CrossOver/<bottle>/<程序>.app`（`Menu Helper`），Bundle ID 形如
/// `com.codeweavers.CrossOverHelper.<bottle 指纹>.<程序指纹>`。可见窗口通常归宿主进程所有，
/// 但由别的程序间接拉起的进程（比如游戏启动器带起来的 Steam）窗口直接归 wine 进程，
/// 这时没有宿主 App，只有环境变量里的启动器标记。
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
    /// `CX_LAUNCHER_BUNDLE_NAME` 一致，用它把窗口和一组 wine 进程对上。
    static func launcherName(for application: NSRunningApplication) -> String? {
        let name = application.bundleURL?.deletingPathExtension().lastPathComponent
            ?? application.localizedName
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    /// bottle 名：宿主 App 在 `~/Applications/CrossOver/<bottle>/<程序>.app`，父目录就是 bottle。
    /// wine 进程环境里的 `CX_BOTTLE` 是同一个值，用它把两个 bottle 里的同名启动器区分开。
    static func bottleName(for application: NSRunningApplication) -> String? {
        let name = application.bundleURL?
            .deletingLastPathComponent()
            .lastPathComponent
        guard let name, !name.isEmpty, name != "CrossOver" else { return nil }
        return name
    }

    /// 没有宿主进程时，用启动器 .app 的 Info.plist 反查 Bundle ID，规则里的 bundleID 才能继续生效。
    static func launcherBundleIdentifier(launcherName: String, bottleName: String?) -> String? {
        guard let bottleName else { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/CrossOver")
            .appendingPathComponent(bottleName)
            .appendingPathComponent("\(launcherName).app")
        return Bundle(url: url)?.bundleIdentifier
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

    struct Count {
        var visible = 0
        var total = 0
    }

    static func ownerPID(_ window: [String: Any]) -> pid_t? {
        guard let raw = window[kCGWindowOwnerPID as String] as? Int else { return nil }
        return pid_t(raw)
    }

    static func appWindowCount(in windows: [[String: Any]], pid: pid_t) -> Int {
        windows.filter { ownerPID($0) == pid && isAppWindow($0) }.count
    }

    /// 真正「看得见」的应用窗口数。退出大屏模式后 CrossOver 会留下一个隐藏的
    /// 大屏窗口仍在窗口列表里，只靠存在性判断会漏掉关窗。
    static func visibleAppWindowCount(in windows: [[String: Any]], pid: pid_t) -> Int {
        windows.filter {
            ownerPID($0) == pid && isAppWindow($0)
                && (($0[kCGWindowIsOnscreen as String] as? Bool) == true)
        }.count
    }

    /// 一次遍历算出每个进程的（可见 / 全部）应用窗口数。
    static func windowCounts(in windows: [[String: Any]]) -> [pid_t: Count] {
        var counts: [pid_t: Count] = [:]
        for window in windows {
            guard let pid = ownerPID(window), isAppWindow(window) else { continue }
            var count = counts[pid] ?? Count()
            count.total += 1
            if (window[kCGWindowIsOnscreen as String] as? Bool) == true { count.visible += 1 }
            counts[pid] = count
        }
        return counts
    }

    /// 判定「窗口是否还存在」，不看它是否可见。
    ///
    /// 全屏窗口（Steam 的大屏模式、别的 Space 里的全屏窗口）在窗口服务器里是
    /// `onscreen = false`，用「可见性」判死会把它们当成关窗。真正关窗时窗口会从列表里消失。
    static func isAppWindow(_ window: [String: Any]) -> Bool {
        guard (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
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

    /// 返回 true 表示「这个 App 的最后一个窗口刚刚关掉」，同一个窗口周期只报一次。
    mutating func observe(windowCount: Int) -> Bool {
        if windowCount > 0 {
            sawWindow = true
            emptySampleCount = 0
            return false
        }
        // 从没见过窗口的 App（后台启动、先建进程后建窗）不参与判定。
        guard sawWindow else { return false }
        emptySampleCount += 1
        guard emptySampleCount >= Self.requiredEmptySamples else { return false }
        sawWindow = false
        emptySampleCount = 0
        return true
    }
}

/// 一次 CrossOver 启动对应的「会话」：启动器名 + bottle。
///
/// 同一会话可能包含宿主 App 和若干 wine 进程，它们的窗口要合并计数——窗口归谁所有
/// 取决于启动方式（直接开启动器时归宿主，被别的程序带起来时归 wine 进程）。
struct CrossOverSession: Hashable {
    let launcher: String
    let bottle: String?
}

/// CrossOver 应用的关窗监视。
///
/// Wine 窗口没有 macOS 原生的关闭按钮，AX 树是空壳（subrole 是 AXUnknown、没有
/// AXCloseButton），既有的「点红点 / ⌘W」两种检测都覆盖不到，只能轮询窗口数。
/// 为了避免常驻轮询，只在确实有 CrossOver 会话运行时才开定时器。
@MainActor
final class CrossOverMonitor {
    /// 0.5 秒足够跟上关窗动作，也不会造成明显的空闲唤醒。
    static let pollInterval: TimeInterval = 0.5

    /// 会话刚启动的这段时间里窗口会反复创建/销毁，不做关窗判定。
    static let startupGrace: TimeInterval = 15

    private struct SessionState {
        var tracker = CrossOverCloseTracker()
        let firstSeen: Date
        var bundleIdentifier: String?
        var pids: Set<pid_t> = []
        var helperPID: pid_t?
        /// 已经发过退出请求：进程退出过程中窗口会消失，别再重复判定一遍。
        var quitIssuedAt: Date?
    }

    private let logger = Logger(subsystem: "fun.bgm.neatquit", category: "CrossOver")
    private let windows: () -> [[String: Any]]
    private let isInstalled: () -> Bool
    private let terminate: (String, String?, pid_t?) -> Void
    private var timer: Timer?
    private var sessions: [CrossOverSession: SessionState] = [:]
    /// 进程 → 会话的缓存：窗口只有 pid，环境变量不必每帧都重新读。
    private var pidSessions: [pid_t: CrossOverSession] = [:]
    /// 窗口全没了之后，需要重新枚举会话里的进程（窗口宿主可能已退出、wine 进程还在），节流到每秒一次。
    private var lastScan: [CrossOverSession: Date] = [:]
    private var observers: [NSObjectProtocol] = []
    private var policy = RulePolicy.default
    private var started = false

    var isRunning: Bool { timer != nil }

    init(windows: @escaping () -> [[String: Any]] = CrossOverMonitor.windowList,
         isInstalled: @escaping () -> Bool = { CrossOver.isInstalled() },
         terminate: @escaping (String, String?, pid_t?) -> Void = { launcherName, bottleName, helperPID in
             DispatchQueue.global(qos: .utility).async {
                 WineProcessTree.terminate(
                     launcherName: launcherName,
                     bottleName: bottleName,
                     helperPID: helperPID
                 )
             }
         }) {
        self.windows = windows
        self.isInstalled = isInstalled
        self.terminate = terminate
    }

    func updatePolicy(_ policy: RulePolicy) {
        self.policy = policy
    }

    /// ⌘W：CrossOver 的窗口没有 macOS 的关闭语义（Wine 会把 ⌘ 映射成 Ctrl，
    /// 具体行为取决于那个 Windows 程序），所以直接把这个会话退掉。
    /// 返回 true 表示事件已处理（吞掉），false 表示照常交给目标 App。
    func handleCommandW(_ application: NSRunningApplication) -> Bool {
        guard started, let session = session(for: application) else { return false }
        let bundleID = application.bundleIdentifier
            ?? CrossOver.launcherBundleIdentifier(launcherName: session.launcher, bottleName: session.bottle)
        guard CloseDecision.action(
            bundleID: bundleID,
            applicationName: session.launcher,
            isStandardWindow: true,
            standardWindowCount: 1,
            policy: policy
        ) == .quit else {
            logger.info("keyboard close ignored: source=crossover reason=rule launcher=\(session.launcher, privacy: .public)")
            return false
        }
        let helperPID = CrossOver.isHostApplication(application) ? application.processIdentifier : nil
        logger.info("quit requested: source=crossover reason=keyboard launcher=\(session.launcher, privacy: .public) bottle=\(session.bottle ?? "-", privacy: .public)")
        if var current = sessions[session] {
            current.quitIssuedAt = Date()
            sessions[session] = current
        }
        terminate(session.launcher, session.bottle, helperPID)
        return true
    }

    /// 前台 App（可能是宿主，也可能是 wine 进程）对应的会话。
    private func session(for application: NSRunningApplication) -> CrossOverSession? {
        if CrossOver.isHostApplication(application) {
            guard let launcher = CrossOver.launcherName(for: application) else { return nil }
            return CrossOverSession(launcher: launcher, bottle: CrossOver.bottleName(for: application))
        }
        guard let resolved = WineProcessTree.session(for: application.processIdentifier) else { return nil }
        return CrossOverSession(launcher: resolved.launcherName, bottle: resolved.bottleName)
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
        sessions.removeAll()
        pidSessions.removeAll()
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

    /// 有窗口或有宿主进程才开定时器；都消失后立刻停掉，恢复空闲。
    private func refresh() {
        guard started, isInstalled() else {
            stopTimer()
            sessions.removeAll()
            pidSessions.removeAll()
            return
        }
        if hostApplications().isEmpty, CrossOverWindowFilter.windowCounts(in: windows()).isEmpty, pidSessions.isEmpty {
            stopTimer()
            sessions.removeAll()
            pidSessions.removeAll()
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
        // 死掉的进程从缓存里清掉，避免 pid 复用和误配。
        pidSessions = pidSessions.filter { WineProcessTree.isAlive($0.key) }

        let snapshot = windows()
        let counts = CrossOverWindowFilter.windowCounts(in: snapshot)
        let hosts = hostApplications()
        guard !counts.isEmpty || !hosts.isEmpty || !pidSessions.isEmpty else {
            stopTimer()
            sessions.removeAll()
            pidSessions.removeAll()
            return
        }

        var sessionPIDs: [CrossOverSession: Set<pid_t>] = [:]
        var sessionHelpers: [CrossOverSession: pid_t] = [:]
        var sessionBundles: [CrossOverSession: String] = [:]

        // 宿主 App 优先：它的路径直接给出启动器名和 bottle，还能顺带拿到 Bundle ID。
        for host in hosts {
            guard let launcher = CrossOver.launcherName(for: host) else { continue }
            let session = CrossOverSession(launcher: launcher, bottle: CrossOver.bottleName(for: host))
            let pid = host.processIdentifier
            sessionPIDs[session, default: []].insert(pid)
            pidSessions[pid] = session
            if sessionHelpers[session] == nil { sessionHelpers[session] = pid }
            if let bundle = host.bundleIdentifier { sessionBundles[session] = bundle }
        }

        // 其余窗口的归属进程：先从环境变量解析会话，之后走缓存。
        for pid in counts.keys where pidSessions[pid] == nil {
            guard let resolved = WineProcessTree.session(for: pid) else { continue }
            pidSessions[pid] = CrossOverSession(launcher: resolved.launcherName, bottle: resolved.bottleName)
        }
        // 已经登记过的进程即使暂时没有窗口也要继续算在会话里：
        // 关窗后宿主会先退出，窗口消失但 wine 进程还活着，这时才轮到判定。
        for (pid, session) in pidSessions {
            sessionPIDs[session, default: []].insert(pid)
        }

        let known = Set(sessions.keys).union(sessionPIDs.keys)
        var nextSessions: [CrossOverSession: SessionState] = [:]

        for session in known {
            var pids = sessionPIDs[session] ?? []
            // 窗口宿主已经退出、窗口也没了：这时会话可能只剩 wine 进程，
            // 必须重新枚举一次，否则会话会被当成「已消失」而永远不判定。
            if pids.isEmpty {
                let last = lastScan[session] ?? .distantPast
                if Date().timeIntervalSince(last) >= 1 {
                    lastScan[session] = Date()
                    pids = Set(WineProcessTree.processes(launcherName: session.launcher, bottleName: session.bottle))
                    for pid in pids { pidSessions[pid] = session }
                }
            }
            var state = sessions[session] ?? SessionState(
                firstSeen: Date(),
                bundleIdentifier: CrossOver.launcherBundleIdentifier(
                    launcherName: session.launcher,
                    bottleName: session.bottle
                )
            )
            state.pids = pids
            state.helperPID = sessionHelpers[session]
            if state.bundleIdentifier == nil { state.bundleIdentifier = sessionBundles[session] }

            let windowCount = windowCount(for: pids, counts: counts)
            let closed = state.tracker.observe(windowCount: windowCount)
            nextSessions[session] = state

            guard closed else { continue }
            if let issuedAt = state.quitIssuedAt, Date().timeIntervalSince(issuedAt) < 5 { continue }
            // 启动期（登录窗口换成主窗口、DLL 初始化）会短暂没有窗口，别在这段时间动手。
            if Date().timeIntervalSince(state.firstSeen) < Self.startupGrace {
                logger.info("close ignored: source=crossover reason=startingUp launcher=\(session.launcher, privacy: .public)")
                continue
            }
            quit(session, state: state)
        }

        sessions = nextSessions.filter { !$0.value.pids.isEmpty }
    }

    /// 会话还有没有「在用的窗口」。
    ///
    /// 先看 Core Graphics 里有没有可见窗口；没有可见窗口时才问辅助功能——
    /// 全屏大屏模式、最小化、别的 Space 里的窗口都不可见，但 AX 里仍然在。
    /// 反过来，退出大屏模式后残留的隐藏大屏窗口只在 Core Graphics 里，AX 里没有，
    /// 所以 AX 说没有窗口、CG 也没有可见窗口时才是真的关窗。
    private func windowCount(for pids: Set<pid_t>, counts: [pid_t: CrossOverWindowFilter.Count]) -> Int {
        guard !pids.isEmpty else { return 0 }

        let visible = pids.reduce(0) { $0 + (counts[$1]?.visible ?? 0) }
        if visible > 0 { return 1 }

        var axTotal = 0
        var axAvailable = false
        for pid in pids {
            if let ax = axWindowCount(pid: pid) {
                axAvailable = true
                axTotal += ax
            }
        }
        if axTotal > 0 { return 1 }
        if axAvailable { return 0 }

        // 没有辅助功能授权（或 wine 进程不响应 AX）时退回窗口列表里的存在性，宁可漏判也不误杀。
        let total = pids.reduce(0) { $0 + (counts[$1]?.total ?? 0) }
        return total > 0 ? 1 : 0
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

    private func quit(_ session: CrossOverSession, state: SessionState) {
        // ⌘H 隐藏整个 App 不算关窗。
        if let helperPID = state.helperPID,
           let helper = NSRunningApplication(processIdentifier: helperPID),
           helper.isHidden {
            logger.info("close ignored: source=crossover reason=hidden launcher=\(session.launcher, privacy: .public)")
            return
        }
        guard CloseDecision.action(
            bundleID: state.bundleIdentifier,
            applicationName: session.launcher,
            isStandardWindow: true,
            standardWindowCount: 1,
            policy: policy
        ) == .quit else {
            logger.info("close ignored: source=crossover reason=rule launcher=\(session.launcher, privacy: .public)")
            return
        }
        // Dock 最小化的窗口也看不见，但它是「还在」，不能当成关窗。
        guard !state.pids.contains(where: { hasMinimizedWindow(pid: $0) }) else {
            logger.info("close ignored: source=crossover reason=minimized launcher=\(session.launcher, privacy: .public)")
            return
        }

        logger.info("quit requested: source=crossover reason=windowClosed launcher=\(session.launcher, privacy: .public) bottle=\(session.bottle ?? "-", privacy: .public)")
        if var current = sessions[session] {
            current.quitIssuedAt = Date()
            sessions[session] = current
        }
        terminate(session.launcher, session.bottle, state.helperPID)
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
