import UIKit

@MainActor
enum NativeShareSheet {
    /// Presents iOS/iPadOS's native `UIActivityViewController` for the given file URL
    /// (giving access to Save to Files, AirDrop, Messages, Mail, and third-party apps).
    @discardableResult
    static func present(
        fileURL: URL,
        onComplete: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard let presenter = topViewController() else {
            return false
        }

        let activityVC = UIActivityViewController(
            activityItems: [fileURL],
            applicationActivities: nil
        )
        activityVC.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in
                onComplete?(completed)
            }
        }

        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: max(16, presenter.view.bounds.maxX - 96),
                y: presenter.view.safeAreaInsets.top + 28,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = [.up, .any]
        }

        presenter.present(activityVC, animated: true)
        return true
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        let root = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
            ?? scenes.first?.windows.first?.rootViewController

        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
