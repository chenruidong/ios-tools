import AVFoundation
import Foundation

protocol JiaobeiAudioPlaying: AnyObject {
    var landingDuration: TimeInterval? { get }
    var onInterruption: (() -> Void)? { get set }

    func prepare()
    @discardableResult
    func playShake() -> Bool
    @discardableResult
    func playLanding(onEnded: @escaping () -> Void) -> Bool
    func stopShake()
    func stopLanding()
    func stopAll()
}

/// Plays the bundled bamboo shake and wood landing recordings with low latency
/// and no user-gesture unlock barrier.
final class JiaobeiAudioPlayer: NSObject, JiaobeiAudioPlaying, AVAudioPlayerDelegate {
    private static let playbackVolume: Float = 0.6

    private var shakePlayer: AVAudioPlayer?
    private var landingPlayer: AVAudioPlayer?
    private var landingEndedHandler: (() -> Void)?
    private var interruptionObserver: NSObjectProtocol?

    var onInterruption: (() -> Void)?

    var landingDuration: TimeInterval? {
        guard let duration = landingPlayer?.duration, duration.isFinite, duration > 0 else {
            return nil
        }
        return duration
    }

    override init() {
        super.init()
        configureSession()
        loadPlayers()
        observeInterruptions()
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func prepare() {
        configureSession()
        if shakePlayer == nil || landingPlayer == nil {
            loadPlayers()
        }
        shakePlayer?.prepareToPlay()
        landingPlayer?.prepareToPlay()
    }

    @discardableResult
    func playShake() -> Bool {
        configureSession()
        guard let player = shakePlayer else { return false }
        player.stop()
        player.currentTime = 0
        player.volume = Self.playbackVolume
        return player.play()
    }

    @discardableResult
    func playLanding(onEnded: @escaping () -> Void) -> Bool {
        configureSession()
        guard let player = landingPlayer else { return false }
        landingEndedHandler = nil
        player.stop()
        player.currentTime = 0
        player.volume = Self.playbackVolume
        landingEndedHandler = onEnded
        let started = player.play()
        if !started {
            landingEndedHandler = nil
        }
        return started
    }

    func stopShake() {
        shakePlayer?.stop()
        shakePlayer?.currentTime = 0
    }

    func stopLanding() {
        landingEndedHandler = nil
        landingPlayer?.stop()
        landingPlayer?.currentTime = 0
    }

    func stopAll() {
        stopShake()
        stopLanding()
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Audio never blocks divination.
        }
    }

    private func loadPlayers() {
        if shakePlayer == nil,
           let url = Bundle.main.url(forResource: "shake", withExtension: "m4a") {
            if let player = try? AVAudioPlayer(contentsOf: url) {
                player.volume = Self.playbackVolume
                player.prepareToPlay()
                shakePlayer = player
            }
        }
        if landingPlayer == nil,
           let url = Bundle.main.url(forResource: "landing-quick", withExtension: "wav") {
            if let player = try? AVAudioPlayer(contentsOf: url) {
                player.delegate = self
                player.volume = Self.playbackVolume
                player.prepareToPlay()
                landingPlayer = player
            }
        }
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                return
            }
            if type == .began {
                self.landingEndedHandler = nil
                self.onInterruption?()
            } else if type == .ended {
                self.configureSession()
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === landingPlayer else { return }
        let callback = landingEndedHandler
        landingEndedHandler = nil
        if let callback {
            DispatchQueue.main.async {
                callback()
            }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard player === landingPlayer else { return }
        landingEndedHandler = nil
        DispatchQueue.main.async { [weak self] in
            self?.onInterruption?()
        }
    }
}
