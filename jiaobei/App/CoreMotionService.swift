import CoreMotion
import Foundation

protocol MotionUpdating: AnyObject {
    func start(handler: @escaping (AccelerationVector, TimeInterval) -> Void)
    func stop()
}

/// Streams gravity-removed user acceleration in m/s^2 directly from CoreMotion
/// with no permission prompt required.
final class CoreMotionService: MotionUpdating {
    private static let standardGravity = 9.80665

    private let manager = CMMotionManager()
    private var isRunning = false

    func start(handler: @escaping (AccelerationVector, TimeInterval) -> Void) {
        guard manager.isDeviceMotionAvailable else { return }
        if isRunning && manager.isDeviceMotionActive { return }
        isRunning = true
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
            guard let self, self.isRunning, let sample else { return }
            let acc = sample.userAcceleration
            let vector = AccelerationVector(
                x: acc.x * Self.standardGravity,
                y: acc.y * Self.standardGravity,
                z: acc.z * Self.standardGravity
            )
            handler(vector, sample.timestamp)
        }
    }

    func stop() {
        isRunning = false
        if manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
    }
}
