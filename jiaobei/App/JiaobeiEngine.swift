import Foundation

protocol CancellableToken {
    func cancel()
}

protocol TimerScheduling {
    @discardableResult
    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> CancellableToken
}

final class DispatchTimerScheduler: TimerScheduling {
    private final class Token: CancellableToken {
        private let workItem: DispatchWorkItem
        init(_ workItem: DispatchWorkItem) {
            self.workItem = workItem
        }
        func cancel() {
            workItem.cancel()
        }
    }

    @discardableResult
    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> CancellableToken {
        let item = DispatchWorkItem(block: action)
        let clamped = max(0, delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + clamped, execute: item)
        return Token(item)
    }
}

/// Coordinates shake detection, toss phases, audio playback, and answer reveal
/// with identical timing and rules to the web app.
@MainActor
final class JiaobeiEngine: ObservableObject {
    static let shakeQuietInterval: TimeInterval = 1.0
    static let flightInterval: TimeInterval = 0.120
    static let landingFallbackDuration: TimeInterval = 1.450
    static let landingWatchdogMargin: TimeInterval = 0.150

    @Published private(set) var currentPair: TossPair = TossPair(leftUp: false, rightUp: false)
    @Published private(set) var resultText: String = "—"
    @Published private(set) var resultNote: String = "準備好了就擲筊"
    @Published private(set) var leftAccessibilityLabel: String = "左筊杯"
    @Published private(set) var rightAccessibilityLabel: String = "右筊杯"
    @Published private(set) var phase: TossPhase = .idle

    var isFlipping: Bool {
        phase != .idle
    }

    var isTossButtonDisabled: Bool {
        phase == .airborne || phase == .landing
    }

    private let detector: ShakeDetector
    private let audio: JiaobeiAudioPlaying
    private let motion: MotionUpdating
    private let scheduler: TimerScheduling
    private let now: () -> TimeInterval
    private let randomBit: () -> Bool

    private var isSceneActive = true
    private var roundId = 0
    private var pendingResult: TossPair?
    private var motionRound = false
    private var quietDeadline: TimeInterval = 0
    private var landingDeadline: TimeInterval = 0

    private var quietTimer: CancellableToken?
    private var flightTimer: CancellableToken?
    private var revealTimer: CancellableToken?

    init(
        detector: ShakeDetector = ShakeDetector(),
        audio: JiaobeiAudioPlaying = JiaobeiAudioPlayer(),
        motion: MotionUpdating = CoreMotionService(),
        scheduler: TimerScheduling = DispatchTimerScheduler(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        randomBit: @escaping () -> Bool = { Bool.random() },
        launchArguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        self.detector = detector
        self.audio = audio
        self.motion = motion
        self.scheduler = scheduler
        self.now = now
        self.randomBit = randomBit

        self.audio.onInterruption = { [weak self] in
            Task { @MainActor in
                self?.finishAtLandingDeadline()
            }
        }

        if applyDemoMode(from: launchArguments) {
            return
        }

        toss(animate: false, fromMotion: false)
    }

    func handleSceneActive() {
        isSceneActive = true
        audio.prepare()
        motion.start { [weak self] vector, timestamp in
            Task { @MainActor in
                self?.handleAcceleration(vector, timestamp: timestamp)
            }
        }
    }

    func handleSceneInactive() {
        isSceneActive = false
        motion.stop()
        cancelRound(note: "已暫停，請重新擲筊")
    }

    func manualToss() {
        if phase == .airborne || phase == .landing { return }
        audio.prepare()
        toss(animate: true, fromMotion: false)
    }

    func handleAcceleration(_ vector: AccelerationVector, timestamp: TimeInterval) {
        guard isSceneActive else { return }
        if (phase == .airborne || phase == .landing) && !motionRound { return }

        let reading = detector.push(vector, timestamp: timestamp)
        guard reading == .advanced else { return }

        if phase == .idle {
            beginSequence()
            motionRound = true
        }
        scheduleQuietToss()
        if phase == .shaking {
            audio.stopLanding()
            audio.stopShake()
            audio.playShake()
        }
    }

    func cancelRound(note: String = "請重新擲筊") {
        let wasActive = phase != .idle
        roundId += 1
        flightTimer?.cancel()
        revealTimer?.cancel()
        flightTimer = nil
        revealTimer = nil
        pendingResult = nil
        landingDeadline = 0
        motionRound = false
        phase = .idle
        audio.stopAll()
        resetDetector()
        if wasActive {
            resultText = "—"
            resultNote = note
            leftAccessibilityLabel = "左筊杯：尚未擲筊"
            rightAccessibilityLabel = "右筊杯：尚未擲筊"
        }
    }

    private func applyDemoMode(from arguments: [String]) -> Bool {
        if arguments.contains("-DemoSheng") {
            showToss(TossPair(leftUp: false, rightUp: true))
            return true
        }
        if arguments.contains("-DemoXiao") {
            showToss(TossPair(leftUp: true, rightUp: true))
            return true
        }
        if arguments.contains("-DemoNu") {
            showToss(TossPair(leftUp: false, rightUp: false))
            return true
        }
        if arguments.contains("-DemoFlipping") {
            showToss(TossPair(leftUp: false, rightUp: true))
            phase = .shaking
            hideAnswer(note: "搖動中，結果尚未揭曉")
            return true
        }
        return false
    }

    private func showToss(_ pair: TossPair) {
        currentPair = pair
        leftAccessibilityLabel = pair.leftAccessibilityLabel
        rightAccessibilityLabel = pair.rightAccessibilityLabel
        resultText = pair.outcome.rawValue
        resultNote = pair.outcome.note
    }

    private func hideAnswer(note: String) {
        resultText = "…"
        resultNote = note
        leftAccessibilityLabel = "左筊杯：擲筊中"
        rightAccessibilityLabel = "右筊杯：擲筊中"
    }

    private func beginSequence() {
        guard phase == .idle else { return }
        roundId += 1
        phase = .shaking
        audio.stopLanding()
        hideAnswer(note: "搖動中，結果尚未揭曉")
    }

    private func resetDetector() {
        quietTimer?.cancel()
        quietTimer = nil
        quietDeadline = 0
        detector.reset()
    }

    private func scheduleQuietToss() {
        quietTimer?.cancel()
        quietDeadline = now() + Self.shakeQuietInterval
        let id = roundId
        quietTimer = scheduler.schedule(after: Self.shakeQuietInterval) { [weak self] in
            Task { @MainActor in
                guard let self, id == self.roundId, self.phase == .shaking else { return }
                self.toss(animate: true, fromMotion: true)
            }
        }
    }

    private func toss(animate: Bool, fromMotion: Bool) {
        if phase == .airborne || phase == .landing { return }
        if !animate {
            showToss(TossPair(leftUp: randomBit(), rightUp: randomBit()))
            return
        }
        beginSequence()
        if !fromMotion {
            resetDetector()
            motionRound = false
        }
        pendingResult = TossPair(leftUp: randomBit(), rightUp: randomBit())
        phase = .airborne
        let id = roundId
        hideAnswer(note: "擲筊中，請稍候")
        flightTimer?.cancel()
        flightTimer = scheduler.schedule(after: Self.flightInterval) { [weak self] in
            Task { @MainActor in
                self?.startLanding(id: id)
            }
        }
    }

    private func startLanding(id: Int) {
        guard id == roundId, phase == .airborne else { return }
        phase = .landing
        audio.stopShake()
        audio.stopLanding()
        hideAnswer(note: "落地中，聲音結束後揭曉")
        let duration = audio.landingDuration ?? Self.landingFallbackDuration
        landingDeadline = now() + duration
        let started = audio.playLanding { [weak self] in
            Task { @MainActor in
                self?.finishRound(id: id)
            }
        }
        if started {
            revealTimer?.cancel()
            revealTimer = scheduler.schedule(after: duration + Self.landingWatchdogMargin) { [weak self] in
                Task { @MainActor in
                    self?.finishRound(id: id)
                }
            }
        } else {
            finishAtLandingDeadline()
        }
    }

    private func finishAtLandingDeadline() {
        guard phase == .landing else { return }
        revealTimer?.cancel()
        let id = roundId
        let remaining = max(0, landingDeadline - now())
        revealTimer = scheduler.schedule(after: remaining) { [weak self] in
            Task { @MainActor in
                self?.finishRound(id: id)
            }
        }
    }

    private func finishRound(id: Int) {
        guard id == roundId, phase == .landing, let result = pendingResult else { return }
        revealTimer?.cancel()
        revealTimer = nil
        // A fresh shake pulse during landing postpones this same sampled result, never resamples.
        let currentTime = now()
        if motionRound && currentTime < quietDeadline {
            revealTimer = scheduler.schedule(after: quietDeadline - currentTime) { [weak self] in
                Task { @MainActor in
                    self?.finishRound(id: id)
                }
            }
            return
        }
        motionRound = false
        audio.stopAll()
        showToss(result)
        pendingResult = nil
        phase = .idle
        landingDeadline = 0
        resetDetector()
    }
}
