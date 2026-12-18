import Combine
import Foundation
import UIKit

/// Connects directly to MacViewerCompanion's native POSIX PTY shell over Tailscale HTTPS.
/// Bypasses Screen Sharing / RFB completely (~50 ms connect, works even when Mac screen is locked).
@MainActor
final class DirectTerminalController: ObservableObject {
    enum State: Equatable {
        case connecting
        case connected
        case exited(Int32?)
        case error(String)
    }

    let host: MacHost
    let isDemoPreview: Bool

    @Published var state: State = .connecting
    @Published var output: String = ""
    @Published var outputVersion: UInt64 = 0
    @Published var shellName: String = "zsh"
    @Published var cols: Int = 52
    @Published var rows: Int = 28
    @Published var statusToast: String?
    @Published var companionURLDisplay: String = ""

    private let companion = CompanionClient()
    private var baseURL: URL?
    private var sessionID: String?
    private var lastSeq: Int = 0
    private var pollTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var pendingResizeTask: Task<Void, Never>?
    private var isStopped = false

    init(host: MacHost, isDemoPreview: Bool = false) {
        self.host = host
        self.isDemoPreview = isDemoPreview
    }

    func start(cols initialCols: Int, rows initialRows: Int, reuseExisting: Bool = true) {
        isStopped = false
        cols = max(24, min(200, initialCols))
        rows = max(10, min(100, initialRows))

        if isDemoPreview {
            loadDemoDirectTerminal()
            return
        }

        pollTask?.cancel()
        state = .connecting

        Task { [weak self] in
            guard let self else { return }
            guard let resolvedURL = await self.resolveCompanionBaseURL() else {
                self.state = .error("Could not discover a Tailscale HTTPS address for \(self.host.host). Set a Tailscale .ts.net address or Companion host in Edit Mac.")
                return
            }
            self.baseURL = resolvedURL
            self.companionURLDisplay = resolvedURL.host ?? resolvedURL.absoluteString

            let openResult = await self.companion.openPTY(
                baseURL: resolvedURL,
                request: PTYOpenRequest(cols: self.cols, rows: self.rows, reuseExisting: reuseExisting)
            )

            guard !self.isStopped else { return }

            switch openResult {
            case .success(let resp):
                if resp.ok, !resp.sessionID.isEmpty {
                    self.sessionID = resp.sessionID
                    self.shellName = resp.shell.isEmpty ? "zsh" : resp.shell
                    self.cols = resp.cols
                    self.rows = resp.rows
                    self.lastSeq = resp.seq
                    self.output = resp.text
                    self.outputVersion &+= 1
                    self.state = resp.running ? .connected : .exited(nil)
                    if resp.running {
                        self.startLongPollLoop()
                    }
                } else {
                    self.state = .error(resp.error ?? "Companion failed to start shell.")
                }
            case .failure(let err):
                let detail = err.localizedDescription
                if detail.contains("404") {
                    self.state = .error("Mac Companion needs an update to support Direct Terminal (PTY). Reinstall MacViewerCompanion on \(self.host.name).")
                } else {
                    self.state = .error("Could not reach Mac Companion at \(resolvedURL.absoluteString): \(detail)")
                }
            }
        }
    }

    func stop() {
        isStopped = true
        pollTask?.cancel()
        pollTask = nil
        pendingResizeTask?.cancel()
        pendingResizeTask = nil
    }

    func startFreshShell() {
        if isDemoPreview {
            output = "alex@mac ~ \n$ "
            outputVersion &+= 1
            showToast("Started fresh shell")
            return
        }
        let oldSession = sessionID
        let url = baseURL
        pollTask?.cancel()
        sessionID = nil
        Task { [weak self] in
            if let oldSession, let url {
                _ = await self?.companion.closePTY(baseURL: url, sessionID: oldSession)
            }
            self?.start(cols: self?.cols ?? 52, rows: self?.rows ?? 28, reuseExisting: false)
        }
    }

    func reconnect() {
        start(cols: cols, rows: rows, reuseExisting: true)
    }

    func sendCommand(_ command: String) {
        if isDemoPreview {
            let trimmed = command
            if !trimmed.isEmpty {
                output += "\n$ \(trimmed)\n"
                if trimmed == "clear" {
                    output = "alex@mac ~/code/ios-tools/macviewer\n$ "
                } else {
                    output += "(direct PTY demo)\nalex@mac ~/code/ios-tools/macviewer\n$ "
                }
                outputVersion &+= 1
            }
            return
        }
        sendRawData(Data((command + "\r").utf8))
    }

    func sendRawText(_ text: String) {
        guard !text.isEmpty else { return }
        if isDemoPreview {
            output += text
            outputVersion &+= 1
            return
        }
        sendRawData(Data(text.utf8))
    }

    func sendRawBytes(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        if isDemoPreview {
            if bytes == [0x03] {
                output += "^C\n$ "
                outputVersion &+= 1
            } else if bytes == [0x0C] {
                output = "alex@mac ~/code/ios-tools/macviewer\n$ "
                outputVersion &+= 1
            }
            return
        }
        sendRawData(Data(bytes))
    }

    func updateViewportSize(cols newCols: Int, rows newRows: Int) {
        let clampedCols = max(24, min(200, newCols))
        let clampedRows = max(10, min(100, newRows))
        guard clampedCols != cols || clampedRows != rows else { return }
        cols = clampedCols
        rows = clampedRows
        guard !isDemoPreview, let baseURL, let sessionID else { return }

        pendingResizeTask?.cancel()
        pendingResizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, let self else { return }
            _ = await self.companion.resizePTY(
                baseURL: baseURL,
                sessionID: sessionID,
                cols: clampedCols,
                rows: clampedRows
            )
        }
    }

    func showToast(_ message: String) {
        statusToast = message
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                self?.statusToast = nil
            }
        }
    }

    // MARK: - Internals

    private func sendRawData(_ data: Data) {
        guard let baseURL, let sessionID else { return }
        Task { [weak self] in
            guard let self else { return }
            let resp = await self.companion.sendPTYInput(
                baseURL: baseURL,
                sessionID: sessionID,
                request: PTYInputRequest(rawData: data)
            )
            if resp?.ok == false, resp?.error == "session_not_running" || resp?.error == "session_not_found" {
                self.state = .exited(nil)
            }
        }
    }

    private func startLongPollLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self, !self.isStopped,
                      let baseURL = self.baseURL,
                      let sessionID = self.sessionID else { break }

                let result = await self.companion.pollPTY(
                    baseURL: baseURL,
                    sessionID: sessionID,
                    sinceSeq: self.lastSeq,
                    waitMs: 2500
                )

                if Task.isCancelled || self.isStopped { break }

                switch result {
                case .success(let resp):
                    consecutiveErrors = 0
                    if !resp.ok {
                        if resp.error == "session_not_found" {
                            // Companion restarted; seamlessly reconnect a fresh PTY
                            self.start(cols: self.cols, rows: self.rows, reuseExisting: true)
                            return
                        }
                        self.state = .error(resp.error ?? "Terminal poll failed")
                        return
                    }
                    if resp.changed {
                        self.lastSeq = resp.seq
                        if let text = resp.text {
                            self.output = text
                            self.outputVersion &+= 1
                        }
                    }
                    if !resp.running {
                        self.state = .exited(resp.exitCode)
                        return
                    }
                    if self.state != .connected {
                        self.state = .connected
                    }

                case .failure(let err):
                    consecutiveErrors += 1
                    if consecutiveErrors >= 4 {
                        self.state = .error("Connection interrupted: \(err.localizedDescription)")
                        return
                    }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
        }
    }

    private func resolveCompanionBaseURL() async -> URL? {
        if let direct = host.companionBaseURL {
            return direct
        }
        if let fqdn = await CompanionClient.discoverTailscaleFQDN(for: host.host),
           let discovered = CompanionEndpointResolver.resolveBaseURL(
            rfbHost: fqdn,
            companionHost: "",
            companionPort: host.companionPort
           ) {
            return discovered
        }
        return nil
    }

    private func loadDemoDirectTerminal() {
        state = .connected
        shellName = "zsh"
        companionURLDisplay = "macmini.ts.net"
        output = """
        alex@mac ~
        $ cd ~/code/ios-tools/macviewer
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ swift test
        Build complete! (1.08s)
        Executed 27 tests, with 0 failures in 3.92s
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ uptime
        12:04  up 4 days,  3:18, 2 users, load averages: 1.42 1.28 1.19
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ _
        """
        outputVersion &+= 1
    }
}
