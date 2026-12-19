import Foundation

struct AccelerationVector: Equatable {
    let x: Double
    let y: Double
    let z: Double

    var isFinite: Bool {
        x.isFinite && y.isFinite && z.isFinite
    }

    var magnitude: Double {
        (x * x + y * y + z * z).squareRoot()
    }
}

enum ShakeReading: Equatable {
    case ignored
    case waiting(armed: Bool)
    case advanced
}

/// Detects distinct strong linear acceleration pulses with hysteresis and debounce,
/// matching the web app's `ShakeDetector` parameters and behavior.
final class ShakeDetector {
    let threshold: Double
    let rearmThreshold: Double
    let minimumGap: TimeInterval

    private(set) var armed: Bool = true
    private(set) var lastPulseAt: TimeInterval?

    init(
        threshold: Double = 12.0,
        rearmThreshold: Double = 5.5,
        minimumGap: TimeInterval = 0.220
    ) {
        self.threshold = threshold
        self.rearmThreshold = rearmThreshold
        self.minimumGap = minimumGap
        reset()
    }

    func reset() {
        armed = true
        lastPulseAt = nil
    }

    func push(_ vector: AccelerationVector, timestamp: TimeInterval) -> ShakeReading {
        guard vector.isFinite, timestamp.isFinite else {
            return .ignored
        }
        let magnitude = vector.magnitude
        guard magnitude.isFinite else {
            return .ignored
        }
        if !armed {
            if magnitude <= rearmThreshold {
                armed = true
            }
            return .waiting(armed: armed)
        }
        if magnitude < threshold {
            return .waiting(armed: true)
        }
        if let last = lastPulseAt, timestamp - last < minimumGap {
            armed = false
            return .ignored
        }
        lastPulseAt = timestamp
        armed = false
        return .advanced
    }
}
