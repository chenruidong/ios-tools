import Foundation

// MARK: - Companion Direct PTY Wire Models

public struct PTYOpenRequest: Codable, Equatable, Sendable {
    public let cols: Int
    public let rows: Int
    public let reuseExisting: Bool

    public init(cols: Int = 56, rows: Int = 28, reuseExisting: Bool = true) {
        self.cols = max(20, min(240, cols))
        self.rows = max(8, min(120, rows))
        self.reuseExisting = reuseExisting
    }
}

public struct PTYOpenResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sessionID: String
    public let shell: String
    public let cols: Int
    public let rows: Int
    public let running: Bool
    public let seq: Int
    public let text: String
    public let error: String?

    public init(
        ok: Bool,
        sessionID: String,
        shell: String = "",
        cols: Int = 56,
        rows: Int = 28,
        running: Bool = false,
        seq: Int = 0,
        text: String = "",
        error: String? = nil
    ) {
        self.ok = ok
        self.sessionID = sessionID
        self.shell = shell
        self.cols = cols
        self.rows = rows
        self.running = running
        self.seq = seq
        self.text = text
        self.error = error
    }
}

public struct PTYInputRequest: Codable, Equatable, Sendable {
    public let text: String?
    public let base64: String?

    public init(text: String) {
        self.text = text
        self.base64 = nil
    }

    public init(rawData: Data) {
        self.text = nil
        self.base64 = rawData.base64EncodedString()
    }

    public var decodedData: Data {
        if let base64, let raw = Data(base64Encoded: base64) {
            return raw
        }
        if let text {
            return Data(text.utf8)
        }
        return Data()
    }
}

public struct PTYResizeRequest: Codable, Equatable, Sendable {
    public let cols: Int
    public let rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = max(20, min(240, cols))
        self.rows = max(8, min(120, rows))
    }
}

public struct PTYPollResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sessionID: String
    public let seq: Int
    public let changed: Bool
    public let running: Bool
    public let exitCode: Int32?
    public let cols: Int
    public let rows: Int
    public let text: String?
    public let error: String?

    public init(
        ok: Bool,
        sessionID: String,
        seq: Int,
        changed: Bool,
        running: Bool,
        exitCode: Int32? = nil,
        cols: Int,
        rows: Int,
        text: String?,
        error: String? = nil
    ) {
        self.ok = ok
        self.sessionID = sessionID
        self.seq = seq
        self.changed = changed
        self.running = running
        self.exitCode = exitCode
        self.cols = cols
        self.rows = rows
        self.text = text
        self.error = error
    }
}

public struct PTYActionResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?

    public init(ok: Bool, error: String? = nil) {
        self.ok = ok
        self.error = error
    }
}

// MARK: - Lightweight Streaming VT100 / ANSI Terminal Screen Buffer

/// Processes raw streaming PTY UTF-8/ANSI output into a clean, garble-free terminal viewport + scrollback.
/// Handles split escape sequences across read boundaries, SGR color stripping, OSC title/cwd sequences,
/// carriage-return progress bars, backspace editing, erase-in-line/display, cursor motion, and alternate screen
/// buffers (`?1049h`/`?1049l`) for interactive TUIs like `less`, `vim`, and `htop`.
public final class PTYTerminalScreen {
    private enum ParseState {
        case normal
        case escape
        case csi(String)
        case osc(sawEscape: Bool)
        case charset
    }

    public private(set) var cols: Int
    public private(set) var rows: Int
    private let maxScrollback: Int

    private var scrollback: [String] = []
    private var grid: [[Character]]
    private var cursorRow: Int = 0
    private var cursorCol: Int = 0
    private var pendingWrap: Bool = false

    // Alternate screen backup (for vim / htop / less / man)
    private var isAlternateScreen: Bool = false
    private var savedMainGrid: [[Character]]?
    private var savedMainRow: Int = 0
    private var savedMainCol: Int = 0

    // Streaming parser state
    private var parseState: ParseState = .normal
    private var pendingUTF8 = Data()

    public init(cols: Int = 56, rows: Int = 28, maxScrollback: Int = 1000) {
        self.cols = max(20, min(240, cols))
        self.rows = max(8, min(120, rows))
        self.maxScrollback = max(50, maxScrollback)
        self.grid = Array(repeating: Array(repeating: " ", count: self.cols), count: self.rows)
    }

    public func resize(cols newCols: Int, rows newRows: Int) {
        let clampedCols = max(20, min(240, newCols))
        let clampedRows = max(8, min(120, newRows))
        guard clampedCols != cols || clampedRows != rows else { return }

        var nextGrid = Array(repeating: Array(repeating: Character(" "), count: clampedCols), count: clampedRows)
        let copyRows = min(rows, clampedRows)
        for r in 0..<copyRows {
            let copyCols = min(cols, clampedCols)
            for c in 0..<copyCols {
                nextGrid[r][c] = grid[r][c]
            }
        }
        grid = nextGrid
        cols = clampedCols
        rows = clampedRows
        cursorRow = min(cursorRow, rows - 1)
        cursorCol = min(cursorCol, cols - 1)
        pendingWrap = false
    }

    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        pendingUTF8.append(data)
        let text = decodeValidUTF8Prefix()
        if !text.isEmpty {
            feed(text)
        }
    }

    public func feed(_ text: String) {
        for scalar in text.unicodeScalars {
            processScalar(scalar)
        }
    }

    public func renderText(maxLines: Int = 600) -> String {
        var lines: [String] = []
        if !isAlternateScreen {
            lines.reserveCapacity(scrollback.count + rows)
            lines.append(contentsOf: scrollback)
        }
        for row in grid {
            lines.append(trimTrailingSpaces(row))
        }

        // Trim leading blank lines when scrollback is empty
        while lines.count > 1, let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }

        // Trim trailing completely empty viewport rows
        while lines.count > 1,
              let last = lines.last,
              last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }

        if lines.count > maxLines {
            lines = Array(lines.suffix(maxLines))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - UTF-8 Chunk Boundary Decoding

    private func decodeValidUTF8Prefix() -> String {
        guard !pendingUTF8.isEmpty else { return "" }
        if let whole = String(data: pendingUTF8, encoding: .utf8) {
            pendingUTF8.removeAll(keepingCapacity: true)
            return whole
        }
        // Check if trailing 1..3 bytes are an incomplete multi-byte UTF-8 sequence
        let maxTail = min(3, pendingUTF8.count)
        for tail in 1...maxTail {
            let cut = pendingUTF8.count - tail
            if cut > 0, let prefix = String(data: pendingUTF8.prefix(cut), encoding: .utf8) {
                pendingUTF8 = Data(pendingUTF8.suffix(tail))
                return prefix
            }
        }
        // Fallback: lossy decode if truly invalid bytes arrived
        let lossy = String(decoding: pendingUTF8, as: UTF8.self)
        pendingUTF8.removeAll(keepingCapacity: true)
        return lossy
    }

    // MARK: - VT100 / ANSI State Machine

    private func processScalar(_ scalar: UnicodeScalar) {
        switch parseState {
        case .normal:
            handleNormalScalar(scalar)

        case .escape:
            switch scalar.value {
            case 0x5B: // '[' -> CSI
                parseState = .csi("")
            case 0x5D: // ']' -> OSC
                parseState = .osc(sawEscape: false)
            case 0x28, 0x29, 0x2A, 0x2B: // '(' ')' '*' '+' -> charset designator
                parseState = .charset
            case 0x4D: // 'M' -> Reverse Index
                if cursorRow > 0 { cursorRow -= 1 }
                parseState = .normal
            case 0x63: // 'c' -> RIS full reset
                clearActiveGrid()
                cursorRow = 0
                cursorCol = 0
                parseState = .normal
            default:
                parseState = .normal
            }

        case .charset:
            parseState = .normal

        case .osc(let sawEscape):
            if scalar.value == 0x07 { // BEL terminates OSC
                parseState = .normal
            } else if sawEscape && scalar.value == 0x5C { // ST (ESC \) terminates OSC
                parseState = .normal
            } else if scalar.value == 0x1B {
                parseState = .osc(sawEscape: true)
            } else {
                parseState = .osc(sawEscape: false)
            }

        case .csi(var seq):
            let v = scalar.value
            if v >= 0x40 && v <= 0x7E {
                executeCSI(params: seq, final: Character(scalar))
                parseState = .normal
            } else {
                if seq.count < 64 {
                    seq.unicodeScalars.append(scalar)
                }
                parseState = .csi(seq)
            }
        }
    }

    private func handleNormalScalar(_ scalar: UnicodeScalar) {
        switch scalar.value {
        case 0x1B: // ESC
            parseState = .escape
        case 0x0D: // CR
            cursorCol = 0
            pendingWrap = false
        case 0x0A, 0x0B, 0x0C: // LF / VT / FF
            lineFeed()
        case 0x08: // BS
            pendingWrap = false
            if cursorCol > 0 {
                cursorCol -= 1
            }
        case 0x09: // TAB (8-column stops)
            pendingWrap = false
            let nextStop = min(cols - 1, ((cursorCol / 8) + 1) * 8)
            cursorCol = nextStop
        case 0x00...0x07, 0x0E...0x1A, 0x1C...0x1F, 0x7F:
            // Ignore non-printable control bytes (BEL, SI/SO, NUL, DEL)
            break
        default:
            putCharacter(Character(scalar))
        }
    }

    private func putCharacter(_ ch: Character) {
        if pendingWrap {
            cursorCol = 0
            lineFeed()
            pendingWrap = false
        }
        grid[cursorRow][cursorCol] = ch
        if cursorCol + 1 >= cols {
            pendingWrap = true
        } else {
            cursorCol += 1
        }
    }

    private func lineFeed() {
        pendingWrap = false
        if cursorRow + 1 < rows {
            cursorRow += 1
        } else {
            if !isAlternateScreen {
                let scrolledOut = trimTrailingSpaces(grid[0])
                scrollback.append(scrolledOut)
                if scrollback.count > maxScrollback {
                    scrollback.removeFirst(scrollback.count - maxScrollback)
                }
            }
            grid.removeFirst()
            grid.append(Array(repeating: " ", count: cols))
        }
    }

    private func executeCSI(params rawParams: String, final: Character) {
        let isPrivate = rawParams.hasPrefix("?")
        let cleanParams = isPrivate ? String(rawParams.dropFirst()) : rawParams
        let nums: [Int] = cleanParams.isEmpty
            ? []
            : cleanParams.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }

        func param(_ idx: Int, default defVal: Int) -> Int {
            guard idx < nums.count, nums[idx] > 0 else { return defVal }
            return nums[idx]
        }

        if isPrivate {
            // Handle alternate screen buffer switches (?1049h / ?1049l / ?47h / ?47l / ?1047h / ?1047l)
            if final == "h" && (nums.contains(1049) || nums.contains(1047) || nums.contains(47)) {
                enterAlternateScreen()
            } else if final == "l" && (nums.contains(1049) || nums.contains(1047) || nums.contains(47)) {
                leaveAlternateScreen()
            }
            return
        }

        switch final {
        case "m":
            // SGR style/color — stripped cleanly for crisp plain monospaced rendering
            break
        case "A": // Cursor Up
            pendingWrap = false
            cursorRow = max(0, cursorRow - param(0, default: 1))
        case "B": // Cursor Down
            pendingWrap = false
            cursorRow = min(rows - 1, cursorRow + param(0, default: 1))
        case "C": // Cursor Forward
            pendingWrap = false
            cursorCol = min(cols - 1, cursorCol + param(0, default: 1))
        case "D": // Cursor Back
            pendingWrap = false
            cursorCol = max(0, cursorCol - param(0, default: 1))
        case "E": // Cursor Next Line
            pendingWrap = false
            cursorRow = min(rows - 1, cursorRow + param(0, default: 1))
            cursorCol = 0
        case "F": // Cursor Previous Line
            pendingWrap = false
            cursorRow = max(0, cursorRow - param(0, default: 1))
            cursorCol = 0
        case "G": // Cursor Horizontal Absolute (1-based)
            pendingWrap = false
            cursorCol = max(0, min(cols - 1, param(0, default: 1) - 1))
        case "H", "f": // Cursor Position (1-based row;col)
            pendingWrap = false
            cursorRow = max(0, min(rows - 1, param(0, default: 1) - 1))
            cursorCol = max(0, min(cols - 1, param(1, default: 1) - 1))
        case "d": // Line Position Absolute (1-based)
            pendingWrap = false
            cursorRow = max(0, min(rows - 1, param(0, default: 1) - 1))
        case "K": // Erase in Line
            pendingWrap = false
            let mode = nums.first ?? 0
            switch mode {
            case 0: // cursor to end of line
                for c in cursorCol..<cols { grid[cursorRow][c] = " " }
            case 1: // start of line to cursor
                for c in 0...cursorCol { grid[cursorRow][c] = " " }
            case 2: // entire line
                grid[cursorRow] = Array(repeating: " ", count: cols)
            default:
                break
            }
        case "J": // Erase in Display
            pendingWrap = false
            let mode = nums.first ?? 0
            switch mode {
            case 0: // cursor to end of screen
                for c in cursorCol..<cols { grid[cursorRow][c] = " " }
                if cursorRow + 1 < rows {
                    for r in (cursorRow + 1)..<rows {
                        grid[r] = Array(repeating: " ", count: cols)
                    }
                }
            case 1: // start of screen to cursor
                for r in 0..<cursorRow {
                    grid[r] = Array(repeating: " ", count: cols)
                }
                for c in 0...cursorCol { grid[cursorRow][c] = " " }
            case 2: // clear entire visible screen (preserve scrollback unless 3J)
                clearActiveGrid()
            case 3: // clear screen + scrollback
                clearActiveGrid()
                if !isAlternateScreen {
                    scrollback.removeAll(keepingCapacity: true)
                }
            default:
                break
            }
        case "P": // Delete characters at cursor
            pendingWrap = false
            let count = min(cols - cursorCol, param(0, default: 1))
            if count > 0 {
                grid[cursorRow].removeSubrange(cursorCol..<(cursorCol + count))
                grid[cursorRow].append(contentsOf: Array(repeating: " ", count: count))
            }
        case "@": // Insert blank characters at cursor
            pendingWrap = false
            let count = min(cols - cursorCol, param(0, default: 1))
            if count > 0 {
                grid[cursorRow].insert(contentsOf: Array(repeating: " ", count: count), at: cursorCol)
                grid[cursorRow] = Array(grid[cursorRow].prefix(cols))
            }
        case "X": // Erase characters at cursor
            pendingWrap = false
            let count = min(cols - cursorCol, param(0, default: 1))
            for c in cursorCol..<(cursorCol + count) {
                grid[cursorRow][c] = " "
            }
        default:
            break
        }
    }

    private func enterAlternateScreen() {
        guard !isAlternateScreen else { return }
        savedMainGrid = grid
        savedMainRow = cursorRow
        savedMainCol = cursorCol
        isAlternateScreen = true
        clearActiveGrid()
        cursorRow = 0
        cursorCol = 0
        pendingWrap = false
    }

    private func leaveAlternateScreen() {
        guard isAlternateScreen else { return }
        isAlternateScreen = false
        if let saved = savedMainGrid {
            grid = saved
            // Refit saved grid if resize happened while in alternate screen
            if grid.count != rows || (grid.first?.count ?? 0) != cols {
                let oldRows = grid.count
                let oldCols = grid.first?.count ?? 0
                var resized = Array(repeating: Array(repeating: Character(" "), count: cols), count: rows)
                for r in 0..<min(oldRows, rows) {
                    for c in 0..<min(oldCols, cols) {
                        resized[r][c] = grid[r][c]
                    }
                }
                grid = resized
            }
            cursorRow = min(savedMainRow, rows - 1)
            cursorCol = min(savedMainCol, cols - 1)
            savedMainGrid = nil
        } else {
            clearActiveGrid()
            cursorRow = 0
            cursorCol = 0
        }
        pendingWrap = false
    }

    private func clearActiveGrid() {
        grid = Array(repeating: Array(repeating: " ", count: cols), count: rows)
    }

    private func trimTrailingSpaces(_ row: [Character]) -> String {
        var end = row.count
        while end > 0 && row[end - 1] == " " {
            end -= 1
        }
        return end == 0 ? "" : String(row[0..<end])
    }
}
