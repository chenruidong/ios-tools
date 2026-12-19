import XCTest
@testable import Jiaobei

private final class FakeAudioPlayer: JiaobeiAudioPlaying {
    var landingDuration: TimeInterval? = 1.44
    var onInterruption: (() -> Void)?
    var startLandingSucceeds = true

    private(set) var prepareCount = 0
    private(set) var shakePlayCount = 0
    private(set) var landingPlayCount = 0
    private(set) var stopShakeCount = 0
    private(set) var stopLandingCount = 0
    private(set) var stopAllCount = 0

    private var pendingLandingCompletion: (() -> Void)?

    func prepare() {
        prepareCount += 1
    }

    func playShake() -> Bool {
        shakePlayCount += 1
        return true
    }

    func playLanding(onEnded: @escaping () -> Void) -> Bool {
        landingPlayCount += 1
        if startLandingSucceeds {
            pendingLandingCompletion = onEnded
            return true
        }
        return false
    }

    func finishLandingAudio() {
        let handler = pendingLandingCompletion
        pendingLandingCompletion = nil
        handler?()
    }

    func stopShake() {
        stopShakeCount += 1
    }

    func stopLanding() {
        stopLandingCount += 1
        pendingLandingCompletion = nil
    }

    func stopAll() {
        stopAllCount += 1
        pendingLandingCompletion = nil
    }
}

private final class FakeMotionService: MotionUpdating {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: ((AccelerationVector, TimeInterval) -> Void)?

    func start(handler: @escaping (AccelerationVector, TimeInterval) -> Void) {
        startCount += 1
        self.handler = handler
    }

    func stop() {
        stopCount += 1
        handler = nil
    }
}

private final class ManualScheduler: TimerScheduling {
    private final class TaskEntry: CancellableToken {
        let fireAt: TimeInterval
        let action: () -> Void
        var isCancelled = false

        init(fireAt: TimeInterval, action: @escaping () -> Void) {
            self.fireAt = fireAt
            self.action = action
        }

        func cancel() {
            isCancelled = true
        }
    }

    var currentTime: TimeInterval = 0
    private var entries: [TaskEntry] = []

    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> CancellableToken {
        let entry = TaskEntry(fireAt: currentTime + max(0, delay), action: action)
        entries.append(entry)
        return entry
    }

    @MainActor
    func advance(by delta: TimeInterval) async {
        let target = currentTime + delta
        while true {
            entries.removeAll { $0.isCancelled }
            guard let next = entries.filter({ $0.fireAt <= target }).min(by: { $0.fireAt < $1.fireAt }) else {
                break
            }
            currentTime = next.fireAt
            next.isCancelled = true
            next.action()
            await Task.yield()
        }
        currentTime = target
    }
}

final class JiaobeiTests: XCTestCase {
    func testOutcomeMapping() {
        XCTAssertEqual(JiaobeiOutcome.outcome(leftUp: true, rightUp: false), .sheng)
        XCTAssertEqual(JiaobeiOutcome.outcome(leftUp: false, rightUp: true), .sheng)
        XCTAssertEqual(JiaobeiOutcome.outcome(leftUp: true, rightUp: true), .xiao)
        XCTAssertEqual(JiaobeiOutcome.outcome(leftUp: false, rightUp: false), .nu)

        XCTAssertEqual(JiaobeiOutcome.sheng.rawValue, "聖筊")
        XCTAssertEqual(JiaobeiOutcome.xiao.rawValue, "笑筊")
        XCTAssertEqual(JiaobeiOutcome.nu.rawValue, "怒筊")
        XCTAssertEqual(JiaobeiOutcome.sheng.note, "兩個筊杯朝向不同")
        XCTAssertEqual(JiaobeiOutcome.xiao.note, "兩個筊杯朝向相同")
        XCTAssertEqual(JiaobeiOutcome.nu.note, "兩個筊杯朝向相同")
    }

    func testShakeDetectorHysteresisAndDebounce() {
        let detector = ShakeDetector()

        // Below threshold does not advance
        XCTAssertEqual(detector.push(AccelerationVector(x: 5, y: 0, z: 0), timestamp: 1.0), .waiting(armed: true))

        // Strong pulse advances and disarms
        XCTAssertEqual(detector.push(AccelerationVector(x: 13, y: 0, z: 0), timestamp: 1.1), .advanced)
        XCTAssertFalse(detector.armed)

        // Remains disarmed above rearmThreshold
        XCTAssertEqual(detector.push(AccelerationVector(x: 8, y: 0, z: 0), timestamp: 1.15), .waiting(armed: false))

        // Rearms at or below rearmThreshold
        XCTAssertEqual(detector.push(AccelerationVector(x: 4, y: 0, z: 0), timestamp: 1.18), .waiting(armed: true))

        // Too soon (< 220ms) is ignored and disarmed
        XCTAssertEqual(detector.push(AccelerationVector(x: 14, y: 0, z: 0), timestamp: 1.25), .ignored)
        XCTAssertFalse(detector.armed)

        // Rearm and pulse after minimumGap advances
        XCTAssertEqual(detector.push(AccelerationVector(x: 1, y: 0, z: 0), timestamp: 1.30), .waiting(armed: true))
        XCTAssertEqual(detector.push(AccelerationVector(x: 14, y: 0, z: 0), timestamp: 1.35), .advanced)

        // Non-finite inputs are ignored
        XCTAssertEqual(detector.push(AccelerationVector(x: .nan, y: 0, z: 0), timestamp: 2.0), .ignored)
        XCTAssertEqual(detector.push(AccelerationVector(x: 15, y: 0, z: 0), timestamp: .infinity), .ignored)
    }

    @MainActor
    func testManualTossLifecycleAndReveal() async {
        let scheduler = ManualScheduler()
        let audio = FakeAudioPlayer()
        let motion = FakeMotionService()
        var bits = [false, false, true, false] // initial: 怒筊, next toss: 聖筊
        var bitIndex = 0
        let engine = JiaobeiEngine(
            audio: audio,
            motion: motion,
            scheduler: scheduler,
            now: { scheduler.currentTime },
            randomBit: {
                defer { bitIndex += 1 }
                return bits[bitIndex]
            },
            launchArguments: []
        )

        // Initial silent toss on launch
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertEqual(engine.resultText, "怒筊")
        XCTAssertEqual(audio.landingPlayCount, 0)

        // Manual toss enters airborne and hides answer
        engine.manualToss()
        XCTAssertEqual(engine.phase, .airborne)
        XCTAssertTrue(engine.isFlipping)
        XCTAssertTrue(engine.isTossButtonDisabled)
        XCTAssertEqual(engine.resultText, "…")
        XCTAssertEqual(engine.resultNote, "擲筊中，請稍候")

        // After 120ms flight, enters landing and plays landing sound
        await scheduler.advance(by: 0.12)
        XCTAssertEqual(engine.phase, .landing)
        XCTAssertEqual(engine.resultNote, "落地中，聲音結束後揭曉")
        XCTAssertEqual(audio.landingPlayCount, 1)

        // Natural landing audio completion reveals result
        audio.finishLandingAudio()
        await Task.yield()
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertFalse(engine.isFlipping)
        XCTAssertFalse(engine.isTossButtonDisabled)
        XCTAssertEqual(engine.resultText, "聖筊")
        XCTAssertEqual(engine.resultNote, "兩個筊杯朝向不同")
        XCTAssertEqual(engine.currentPair, TossPair(leftUp: true, rightUp: false))
    }

    @MainActor
    func testShakeRoundAndPostponementWithoutResampling() async {
        let scheduler = ManualScheduler()
        let audio = FakeAudioPlayer()
        let motion = FakeMotionService()
        let bits = [false, false, true, true] // initial: 怒筊, shake round: 笑筊
        var bitIndex = 0
        let engine = JiaobeiEngine(
            audio: audio,
            motion: motion,
            scheduler: scheduler,
            now: { scheduler.currentTime },
            randomBit: {
                defer { bitIndex += 1 }
                return bits[bitIndex]
            },
            launchArguments: []
        )

        // First shake starts shaking phase and plays bamboo shake sound
        engine.handleAcceleration(AccelerationVector(x: 15, y: 0, z: 0), timestamp: 1.0)
        XCTAssertEqual(engine.phase, .shaking)
        XCTAssertEqual(audio.shakePlayCount, 1)
        XCTAssertEqual(engine.resultText, "…")

        // Rearm + second shake restarts shake sound and extends quiet window
        scheduler.currentTime = 0.4
        engine.handleAcceleration(AccelerationVector(x: 1, y: 0, z: 0), timestamp: 1.2)
        engine.handleAcceleration(AccelerationVector(x: 15, y: 0, z: 0), timestamp: 1.4)
        XCTAssertEqual(audio.shakePlayCount, 2)

        // Quiet for 1.0s triggers airborne -> 0.12s triggers landing
        await scheduler.advance(by: 1.0)
        XCTAssertEqual(engine.phase, .airborne)
        await scheduler.advance(by: 0.12)
        XCTAssertEqual(engine.phase, .landing)
        XCTAssertEqual(bitIndex, 4) // sampled once

        // Another shake pulse during landing postpones reveal without resampling
        engine.handleAcceleration(AccelerationVector(x: 1, y: 0, z: 0), timestamp: 2.5)
        scheduler.currentTime += 0.2
        engine.handleAcceleration(AccelerationVector(x: 15, y: 0, z: 0), timestamp: 2.8)

        // Audio finishes early, but quietDeadline hasn't elapsed yet
        audio.finishLandingAudio()
        await Task.yield()
        XCTAssertEqual(engine.phase, .landing)
        XCTAssertEqual(bitIndex, 4) // still not resampled

        // Once quiet window finishes, original sampled answer reveals
        await scheduler.advance(by: 1.0)
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertEqual(engine.resultText, "笑筊")
        XCTAssertEqual(bitIndex, 4)
    }

    @MainActor
    func testSceneInactiveCancelsActiveRound() async {
        let scheduler = ManualScheduler()
        let audio = FakeAudioPlayer()
        let motion = FakeMotionService()
        let engine = JiaobeiEngine(
            audio: audio,
            motion: motion,
            scheduler: scheduler,
            now: { scheduler.currentTime },
            randomBit: { true },
            launchArguments: []
        )

        engine.handleSceneActive()
        XCTAssertEqual(motion.startCount, 1)

        engine.manualToss()
        XCTAssertEqual(engine.phase, .airborne)

        engine.handleSceneInactive()
        XCTAssertEqual(motion.stopCount, 1)
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertEqual(engine.resultText, "—")
        XCTAssertEqual(engine.resultNote, "已暫停，請重新擲筊")
        XCTAssertGreaterThan(audio.stopAllCount, 0)
    }

    @MainActor
    func testBundledSoundsAndAssetsExist() {
        XCTAssertNotNil(Bundle.main.url(forResource: "shake", withExtension: "m4a"))
        XCTAssertNotNil(Bundle.main.url(forResource: "landing-quick", withExtension: "wav"))
    }
}
