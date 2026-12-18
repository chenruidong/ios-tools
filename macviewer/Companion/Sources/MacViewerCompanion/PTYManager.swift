import Darwin
import Foundation
import RFBCore

/// Manages real POSIX PTY login shells (`forkpty`) inside the user's macOS LaunchAgent session.
/// Provides sub-10ms long-poll streaming, native `TIOCSWINSZ` iPhone sizing, and clean shutdown.
final class PTYManager {
    private final class Session {
        let id: String
        let shell: String
        let childPID: pid_t
        var masterFD: Int32
        var readSource: DispatchSourceRead?

        let condition = NSCondition()
        let screen: PTYTerminalScreen
        var seq: Int = 0
        var running: Bool = true
        var exitCode: Int32?
        var lastActivity: Date = Date()

        init(id: String, shell: String, childPID: pid_t, masterFD: Int32, cols: Int, rows: Int) {
            self.id = id
            self.shell = shell
            self.childPID = childPID
            self.masterFD = masterFD
            self.screen = PTYTerminalScreen(cols: cols, rows: rows)
        }
    }

    private let ioQueue = DispatchQueue(label: "macviewer.companion.pty.io", qos: .userInitiated, attributes: .concurrent)
    private let sessionsLock = NSLock()
    private var sessions: [String: Session] = [:]
    private var mostRecentSessionID: String?
    private let maxSessions = 4

    func open(request: PTYOpenRequest) -> PTYOpenResponse {
        // Reuse an existing live shell if requested so re-opening on iPhone preserves cwd & history
        if request.reuseExisting, let existing = findActiveSession() {
            resize(session: existing, cols: request.cols, rows: request.rows)
            return snapshotResponse(for: existing)
        }

        let shellPath = resolveLoginShell()
        let shellName = (shellPath as NSString).lastPathComponent
        let loginArg0 = "-\(shellName)"
        let homeDir = NSHomeDirectory()
        let userName = NSUserName()

        // Build clean login environment BEFORE fork() (must be async-signal-safe inside child)
        var envDict = ProcessInfo.processInfo.environment
        envDict["TERM"] = "xterm-256color"
        envDict["COLORTERM"] = "truecolor"
        envDict["TERM_PROGRAM"] = "MacViewer"
        envDict["HOME"] = homeDir
        envDict["USER"] = userName
        envDict["LOGNAME"] = userName
        envDict["SHELL"] = shellPath
        envDict["LANG"] = envDict["LANG"] ?? "en_US.UTF-8"
        envDict["LC_ALL"] = envDict["LC_ALL"] ?? "en_US.UTF-8"
        let defaultPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existingPath = envDict["PATH"], !existingPath.contains("/opt/homebrew/bin") {
            envDict["PATH"] = "\(defaultPath):\(existingPath)"
        } else if envDict["PATH"] == nil {
            envDict["PATH"] = defaultPath
        }

        let cShell = strdup(shellPath)
        let cArg0 = strdup(loginArg0)
        let cHome = strdup(homeDir)
        var cEnvStrings: [UnsafeMutablePointer<CChar>?] = envDict.map { strdup("\($0.key)=\($0.value)") }
        cEnvStrings.append(nil)
        var cArgv: [UnsafeMutablePointer<CChar>?] = [cArg0, nil]

        defer {
            free(cShell)
            free(cArg0)
            free(cHome)
            for ptr in cEnvStrings where ptr != nil {
                free(ptr)
            }
        }

        var ws = winsize(
            ws_row: UInt16(clamping: request.rows),
            ws_col: UInt16(clamping: request.cols),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        var masterFD: Int32 = -1
        let pid = forkpty(&masterFD, nil, nil, &ws)
        if pid < 0 {
            let err = errno
            return PTYOpenResponse(ok: false, sessionID: "", error: "forkpty_failed_\(err)")
        }

        if pid == 0 {
            // Child process: async-signal-safe POSIX calls only
            if let cHome {
                _ = Darwin.chdir(cHome)
            }
            cArgv.withUnsafeMutableBufferPointer { argvBuf in
                cEnvStrings.withUnsafeMutableBufferPointer { envBuf in
                    _ = Darwin.execve(cShell, argvBuf.baseAddress, envBuf.baseAddress)
                }
            }
            Darwin._exit(127)
        }

        // Parent process: configure masterFD non-blocking + CLOEXEC
        let flags = fcntl(masterFD, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(masterFD, F_SETFD, FD_CLOEXEC)

        let id = UUID().uuidString.lowercased()
        let session = Session(
            id: id,
            shell: shellName,
            childPID: pid,
            masterFD: masterFD,
            cols: request.cols,
            rows: request.rows
        )

        let source = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: ioQueue)
        source.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            self.drainMasterFD(session)
        }
        source.setCancelHandler {
            if session.masterFD >= 0 {
                Darwin.close(session.masterFD)
                session.masterFD = -1
            }
        }
        session.readSource = source

        sessionsLock.withLock {
            evictOldSessionsIfNeededLocked()
            sessions[id] = session
            mostRecentSessionID = id
        }
        source.resume()

        // Wait briefly (up to 160ms) for the initial shell prompt to render so first response is already populated
        waitForInitialOutput(session: session, timeoutSeconds: 0.16)
        return snapshotResponse(for: session)
    }

    func poll(id: String, sinceSeq: Int, waitMs: Int) -> PTYPollResponse {
        guard let session = sessionFor(id: id) else {
            return PTYPollResponse(
                ok: false,
                sessionID: id,
                seq: sinceSeq,
                changed: false,
                running: false,
                cols: 56,
                rows: 28,
                text: nil,
                error: "session_not_found"
            )
        }

        let clampedWaitMs = max(0, min(4000, waitMs))
        let deadline = Date().addingTimeInterval(Double(clampedWaitMs) / 1000.0)

        session.condition.lock()
        while session.seq <= sinceSeq && session.running {
            if clampedWaitMs == 0 || !session.condition.wait(until: deadline) {
                break
            }
        }
        let currentSeq = session.seq
        let isRunning = session.running
        let exitCode = session.exitCode
        let cols = session.screen.cols
        let rows = session.screen.rows
        let changed = currentSeq > sinceSeq || !isRunning
        let rendered: String? = changed ? session.screen.renderText() : nil
        session.lastActivity = Date()
        session.condition.unlock()

        return PTYPollResponse(
            ok: true,
            sessionID: id,
            seq: currentSeq,
            changed: changed,
            running: isRunning,
            exitCode: exitCode,
            cols: cols,
            rows: rows,
            text: rendered
        )
    }

    func writeInput(id: String, data: Data) -> PTYActionResponse {
        guard let session = sessionFor(id: id) else {
            return PTYActionResponse(ok: false, error: "session_not_found")
        }
        guard !data.isEmpty else { return PTYActionResponse(ok: true) }

        session.condition.lock()
        let fd = session.masterFD
        let isRunning = session.running
        session.lastActivity = Date()
        session.condition.unlock()

        guard isRunning, fd >= 0 else {
            return PTYActionResponse(ok: false, error: "session_not_running")
        }

        var writeError: Int32 = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            var retries = 0
            while offset < data.count {
                let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 {
                    offset += n
                    retries = 0
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && retries < 25 {
                    retries += 1
                    usleep(4_000)
                } else {
                    writeError = errno
                    break
                }
            }
        }

        if writeError != 0 {
            return PTYActionResponse(ok: false, error: "write_failed_\(writeError)")
        }
        return PTYActionResponse(ok: true)
    }

    func resize(id: String, cols: Int, rows: Int) -> PTYActionResponse {
        guard let session = sessionFor(id: id) else {
            return PTYActionResponse(ok: false, error: "session_not_found")
        }
        resize(session: session, cols: cols, rows: rows)
        return PTYActionResponse(ok: true)
    }

    func close(id: String) -> PTYActionResponse {
        let removed: Session? = sessionsLock.withLock {
            if mostRecentSessionID == id {
                mostRecentSessionID = nil
            }
            return sessions.removeValue(forKey: id)
        }
        guard let session = removed else {
            return PTYActionResponse(ok: false, error: "session_not_found")
        }
        terminate(session: session)
        return PTYActionResponse(ok: true)
    }

    func closeAll() {
        let all: [Session] = sessionsLock.withLock {
            let list = Array(sessions.values)
            sessions.removeAll()
            mostRecentSessionID = nil
            return list
        }
        for session in all {
            terminate(session: session)
        }
    }

    // MARK: - Internals

    private func findActiveSession() -> Session? {
        sessionsLock.withLock {
            if let recentID = mostRecentSessionID, let s = sessions[recentID] {
                s.condition.lock()
                let alive = s.running
                s.condition.unlock()
                if alive { return s }
            }
            for s in sessions.values {
                s.condition.lock()
                let alive = s.running
                s.condition.unlock()
                if alive {
                    mostRecentSessionID = s.id
                    return s
                }
            }
            return nil
        }
    }

    private func sessionFor(id: String) -> Session? {
        sessionsLock.withLock { sessions[id] }
    }

    private func resize(session: Session, cols: Int, rows: Int) {
        let clampedCols = max(20, min(240, cols))
        let clampedRows = max(8, min(120, rows))
        session.condition.lock()
        let fd = session.masterFD
        let isRunning = session.running
        session.screen.resize(cols: clampedCols, rows: clampedRows)
        session.lastActivity = Date()
        session.condition.unlock()

        if isRunning && fd >= 0 {
            var ws = winsize(
                ws_row: UInt16(clamping: clampedRows),
                ws_col: UInt16(clamping: clampedCols),
                ws_xpixel: 0,
                ws_ypixel: 0
            )
            _ = ioctl(fd, TIOCSWINSZ, &ws)
        }
    }

    private func drainMasterFD(_ session: Session) {
        var chunk = [UInt8](repeating: 0, count: 8192)
        var collected = Data()
        var reachedEOF = false

        while true {
            let fd = session.masterFD
            if fd < 0 {
                reachedEOF = true
                break
            }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                collected.append(contentsOf: chunk[0..<n])
                if collected.count >= 65_536 {
                    break
                }
            } else if n == 0 {
                reachedEOF = true
                break
            } else {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                // On macOS, EIO on PTY master means the slave process exited
                reachedEOF = true
                break
            }
        }

        if !collected.isEmpty || reachedEOF {
            session.condition.lock()
            if !collected.isEmpty {
                session.screen.feed(collected)
                session.seq &+= 1
                session.lastActivity = Date()
            }
            if reachedEOF && session.running {
                session.running = false
                session.exitCode = reapChild(pid: session.childPID)
                session.seq &+= 1
                session.readSource?.cancel()
                session.readSource = nil
            }
            session.condition.broadcast()
            session.condition.unlock()
        }
    }

    private func waitForInitialOutput(session: Session, timeoutSeconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        session.condition.lock()
        while session.seq == 0 && session.running {
            if !session.condition.wait(until: deadline) {
                break
            }
        }
        session.condition.unlock()
    }

    private func snapshotResponse(for session: Session) -> PTYOpenResponse {
        session.condition.lock()
        let resp = PTYOpenResponse(
            ok: true,
            sessionID: session.id,
            shell: session.shell,
            cols: session.screen.cols,
            rows: session.screen.rows,
            running: session.running,
            seq: session.seq,
            text: session.screen.renderText()
        )
        session.condition.unlock()
        return resp
    }

    private func terminate(session: Session) {
        session.condition.lock()
        let pid = session.childPID
        let wasRunning = session.running
        session.running = false
        session.readSource?.cancel()
        session.readSource = nil
        session.condition.broadcast()
        session.condition.unlock()

        if wasRunning && pid > 0 {
            _ = Darwin.kill(-pid, SIGHUP)
            _ = Darwin.kill(pid, SIGTERM)
            _ = reapChild(pid: pid)
        }
    }

    private func reapChild(pid: pid_t) -> Int32? {
        guard pid > 0 else { return nil }
        var status: Int32 = 0
        let r = Darwin.waitpid(pid, &status, WNOHANG)
        if r == pid {
            if (status & 0x7f) == 0 {
                return (status >> 8) & 0xff
            }
            return -(status & 0x7f)
        }
        return nil
    }

    private func evictOldSessionsIfNeededLocked() {
        // First drop dead sessions
        for (id, s) in sessions {
            s.condition.lock()
            let alive = s.running
            s.condition.unlock()
            if !alive {
                sessions.removeValue(forKey: id)
            }
        }
        // If still at capacity, close the least recently active session
        while sessions.count >= maxSessions {
            if let oldest = sessions.values.min(by: { $0.lastActivity < $1.lastActivity }) {
                sessions.removeValue(forKey: oldest.id)
                terminate(session: oldest)
            } else {
                break
            }
        }
    }

    private func resolveLoginShell() -> String {
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if let pw = getpwuid(getuid()), let shellPtr = pw.pointee.pw_shell {
            let shell = String(cString: shellPtr)
            if FileManager.default.isExecutableFile(atPath: shell) {
                return shell
            }
        }
        return "/bin/zsh"
    }
}
