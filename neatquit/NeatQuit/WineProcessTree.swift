import Darwin
import Foundation

/// CrossOver（Wine）程序的识别与终止。
///
/// 这类程序没有可用的正常退出通道：`NSRunningApplication.terminate()` 对 CrossOver 生成的
/// 宿主 App 会返回 true 而进程不动；`wineserver -k` 又是按 bottle 生效，会连带关掉同一 bottle
/// 里的其他程序。进程树也不能用：CrossOver 的 wine 进程全部被 launchd 收养（ppid 都是 1），
/// 和宿主 App 没有父子关系。
///
/// 可靠的分组方式是 CrossOver 自己写进环境变量的 `CX_LAUNCHER_BUNDLE_NAME=<启动器名>` 和
/// `CX_BOTTLE=<bottle 名>`：同一个 CrossOver App 的 steam.exe / steamwebhelper.exe 都带同样的值，
/// 而不同 bottle 里的同名启动器（比如两个 Steam）靠 bottle 名区分。关窗退出因此按这两项终止。
enum WineProcessTree {
    /// 启动器名在环境变量里的键。
    static let launcherNameKey = "CX_LAUNCHER_BUNDLE_NAME="
    /// bottle 名：CrossOver 直接给了 `CX_BOTTLE`，老一点的版本只能从 `WINEPREFIX` 路径末段取。
    static let bottleNameKey = "CX_BOTTLE="
    static let winePrefixKey = "WINEPREFIX="

    /// `KERN_PROCARGS2` 的结果解析：argc、可执行路径、argv、环境变量，都以 NUL 分隔。
    static func parse(_ buffer: [UInt8]) -> (args: [String], env: [String]) {
        guard buffer.count > MemoryLayout<Int32>.size else { return ([], []) }
        let argCount = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = MemoryLayout<Int32>.size
        // 跳过可执行路径与对齐用的空字节。
        while index < buffer.count, buffer[index] != 0 { index += 1 }
        while index < buffer.count, buffer[index] == 0 { index += 1 }

        func readString() -> String? {
            guard index < buffer.count else { return nil }
            let start = index
            while index < buffer.count, buffer[index] != 0 { index += 1 }
            let value = String(bytes: buffer[start..<index], encoding: .utf8) ?? ""
            index += 1
            return value
        }

        var args: [String] = []
        for _ in 0..<max(0, argCount) {
            guard let value = readString() else { break }
            args.append(value)
        }
        // argv 与 env 之间可能夹着对齐用的空字节，遇到空串要继续读下去。
        var env: [String] = []
        while let value = readString() {
            if !value.isEmpty { env.append(value) }
        }
        return (args, env)
    }

    static func launcherName(inEnvironment env: [String]) -> String? {
        guard let entry = env.first(where: { $0.hasPrefix(launcherNameKey) }) else { return nil }
        let value = String(entry.dropFirst(launcherNameKey.count))
        return value.isEmpty ? nil : value
    }

    static func bottleName(inEnvironment env: [String]) -> String? {
        if let entry = env.first(where: { $0.hasPrefix(bottleNameKey) }) {
            let value = String(entry.dropFirst(bottleNameKey.count))
            if !value.isEmpty { return value }
        }
        guard let entry = env.first(where: { $0.hasPrefix(winePrefixKey) }) else { return nil }
        let prefix = String(entry.dropFirst(winePrefixKey.count))
        let name = (prefix as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// 这条环境变量是否属于「这个 bottle 里的这个 App」。
    /// 两个 bottle 里可能有同名启动器（都叫 Steam），所以必须连 bottle 一起比。
    static func matches(environment: [String], launcherName expectedLauncher: String, bottleName expectedBottle: String?) -> Bool {
        guard Self.launcherName(inEnvironment: environment) == expectedLauncher else { return false }
        guard let expectedBottle else { return true }
        return Self.bottleName(inEnvironment: environment) == expectedBottle
    }

    /// 进程所属的 CrossOver 会话；不是 CrossOver 启动的进程返回 nil。
    static func session(for pid: pid_t) -> (launcherName: String, bottleName: String?)? {
        let env = processArguments(pid).env
        guard let launcher = launcherName(inEnvironment: env) else { return nil }
        return (launcher, bottleName(inEnvironment: env))
    }

    static func processArguments(_ pid: pid_t) -> (args: [String], env: [String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return ([], []) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return ([], []) }
        if buffer.count > size { buffer.removeLast(buffer.count - size) }
        return parse(buffer)
    }

    /// 当前属于同一个 CrossOver App 的全部 wine 进程。
    static func processes(launcherName: String, bottleName: String?) -> [pid_t] {
        let capacity = 4096
        var pids = [pid_t](repeating: 0, count: capacity)
        let byteCount = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &pids,
            Int32(capacity * MemoryLayout<pid_t>.size)
        )
        guard byteCount > 0 else { return [] }
        let selfPID = getpid()
        var matches: [pid_t] = []
        for index in 0..<(Int(byteCount) / MemoryLayout<pid_t>.size) {
            let pid = pids[index]
            guard pid > 0, pid != selfPID else { continue }
            let env = processArguments(pid).env
            if Self.matches(environment: env, launcherName: launcherName, bottleName: bottleName) {
                matches.append(pid)
            }
        }
        return matches
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        pid > 0 && Darwin.kill(pid, 0) == 0
    }

    /// 结束这个 CrossOver App：先 SIGTERM 它的全部 wine 进程，超时再 SIGKILL；宿主 App 只是
    /// 窗口外壳，wine 进程退出后通常会自己走，没走就一起收掉。返回是否已经清干净。
    @discardableResult
    static func terminate(launcherName: String, bottleName: String?, helperPID: pid_t? = nil, grace: TimeInterval = 1.5) -> Bool {
        var targets = processes(launcherName: launcherName, bottleName: bottleName)
        if let helperPID, isAlive(helperPID) {
            targets.append(helperPID)
        }
        guard !targets.isEmpty else { return true }

        for pid in targets { Darwin.kill(pid, SIGTERM) }
        waitForExit(targets, timeout: grace)
        for pid in targets where isAlive(pid) { Darwin.kill(pid, SIGKILL) }

        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, targets.contains(where: { isAlive($0) }) {
            usleep(50_000)
        }
        return !targets.contains(where: { isAlive($0) })
    }

    private static func waitForExit(_ pids: [pid_t], timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, pids.contains(where: { isAlive($0) }) {
            usleep(50_000)
        }
    }
}
