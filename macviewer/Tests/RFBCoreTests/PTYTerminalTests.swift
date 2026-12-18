import XCTest
@testable import RFBCore

final class PTYTerminalTests: XCTestCase {
    func testStripsSGRAndOSCAndHandlesSplitEscapesAcrossChunks() {
        let screen = PTYTerminalScreen(cols: 48, rows: 12)
        // Split ANSI color + OSC title sequence across chunk boundaries
        screen.feed(Data("\u{1B}]0;zsh — macviewer\u{07}\u{1B}[32m$ \u{1B}".utf8))
        screen.feed(Data("[0mgit status -sb\r\n\u{1B}[31m M\u{1B}[0m README.md\r\n".utf8))
        XCTAssertEqual(screen.renderText(), "$ git status -sb\n M README.md")
    }

    func testCarriageReturnProgressBarAndBackspaceEditing() {
        let screen = PTYTerminalScreen(cols: 40, rows: 10)
        screen.feed("Downloading 10%\rDownloading 65%\rDownloading 100%\r\n")
        screen.feed("$ lsx\u{08} -la\r\n")
        XCTAssertEqual(screen.renderText(), "Downloading 100%\n$ ls -la")
    }

    func testClearScreenAndEraseLine() {
        let screen = PTYTerminalScreen(cols: 40, rows: 10)
        screen.feed("old line 1\r\nold line 2\r\n")
        screen.feed("\u{1B}[2J\u{1B}[H$ pwd\r\n/Users/demo\r\n$ abcdef\u{1B}[3D\u{1B}[K")
        XCTAssertEqual(screen.renderText(), "$ pwd\n/Users/demo\n$ abc")
    }

    func testAlternateScreenPreservesMainScrollback() {
        let screen = PTYTerminalScreen(cols: 40, rows: 8)
        screen.feed("$ echo hello\r\nhello\r\n$ ")
        // Enter alternate screen (e.g., vim / less)
        screen.feed("\u{1B}[?1049h\u{1B}[H-- VIM BUFFER --\r\nline 1")
        XCTAssertEqual(screen.renderText(), "-- VIM BUFFER --\nline 1")
        // Leave alternate screen -> restores main buffer cleanly
        screen.feed("\u{1B}[?1049l")
        XCTAssertEqual(screen.renderText(), "$ echo hello\nhello\n$")
    }

    func testPTYDTOsAndCapabilitiesBackwardsCompatibility() throws {
        let legacyCaps = #"{"accessibilityTrusted":true,"supportsWindowFocus":true,"supportsTextExtraction":true}"#
        let decodedCaps = try JSONDecoder().decode(CompanionCapabilities.self, from: Data(legacyCaps.utf8))
        XCTAssertFalse(decodedCaps.supportsPTY)

        let rawCtrlC = PTYInputRequest(rawData: Data([0x03]))
        let encoded = try JSONEncoder().encode(rawCtrlC)
        let decoded = try JSONDecoder().decode(PTYInputRequest.self, from: encoded)
        XCTAssertEqual(decoded.decodedData, Data([0x03]))
    }
}
