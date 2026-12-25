import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Extracts text from `NSItemProvider`s delivered by `UIPasteControl` / `UIPasteConfigurationSupporting`,
/// avoiding programmatic reads of `UIPasteboard.general` so iOS/iPadOS never shows the "Allow Paste" alert.
enum ClipboardTextExtractor {
    static let acceptableTypeIdentifiers: [String] = [
        UTType.utf8PlainText.identifier,
        UTType.plainText.identifier,
        UTType.text.identifier,
        UTType.url.identifier
    ]

    static func makePasteConfiguration() -> UIPasteConfiguration {
        let config = UIPasteConfiguration(forAccepting: NSString.self)
        config.addTypeIdentifiers(forAccepting: NSURL.self)
        var ids = config.acceptableTypeIdentifiers
        for id in acceptableTypeIdentifiers where !ids.contains(id) {
            ids.append(id)
        }
        config.acceptableTypeIdentifiers = ids
        return config
    }

    static func canExtractText(from itemProviders: [NSItemProvider]) -> Bool {
        itemProviders.contains { provider in
            if provider.canLoadObject(ofClass: NSString.self) || provider.canLoadObject(ofClass: NSURL.self) {
                return true
            }
            return acceptableTypeIdentifiers.contains { provider.hasItemConformingToTypeIdentifier($0) }
        }
    }

    static func loadText(from itemProviders: [NSItemProvider], completion: @escaping @MainActor (String?) -> Void) {
        guard !itemProviders.isEmpty else {
            Task { @MainActor in completion(nil) }
            return
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var results = Array<String?>(repeating: nil, count: itemProviders.count)

        for (index, provider) in itemProviders.enumerated() {
            if provider.canLoadObject(ofClass: NSString.self) {
                group.enter()
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    if let nsString = object as? NSString {
                        lock.lock()
                        results[index] = nsString as String
                        lock.unlock()
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                    if let data, let str = String(data: data, encoding: .utf8) {
                        lock.lock()
                        results[index] = str
                        lock.unlock()
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                    if let data, let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                        lock.lock()
                        results[index] = str
                        lock.unlock()
                    }
                    group.leave()
                }
            } else if provider.canLoadObject(ofClass: NSURL.self) {
                group.enter()
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    if let url = object as? NSURL, let str = url.absoluteString, !str.isEmpty {
                        lock.lock()
                        results[index] = str
                        lock.unlock()
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let joined = results
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let output = joined.isEmpty ? nil : joined
            Task { @MainActor in
                completion(output)
            }
        }
    }
}

/// UIKit container hosting a system `UIPasteControl` with an opaque high-contrast dark theme
/// so tapping Paste grants clipboard access immediately without the iOS/iPadOS "Allow Paste" alert.
final class SecurePasteButtonView: UIView {
    var onPasteText: ((String) -> Void)?

    let pasteControl: UIPasteControl

    init(
        displayMode: UIPasteControl.DisplayMode = .iconAndLabel,
        cornerRadius: CGFloat = 8,
        backgroundColor: UIColor = UIColor(red: 0.21, green: 0.23, blue: 0.28, alpha: 1.0),
        foregroundColor: UIColor = .white
    ) {
        let config = UIPasteControl.Configuration()
        config.displayMode = displayMode
        config.cornerStyle = .fixed
        config.cornerRadius = cornerRadius
        config.baseBackgroundColor = backgroundColor
        config.baseForegroundColor = foregroundColor
        self.pasteControl = UIPasteControl(configuration: config)

        super.init(frame: .zero)
        self.backgroundColor = .clear
        self.pasteConfiguration = ClipboardTextExtractor.makePasteConfiguration()

        pasteControl.target = self
        pasteControl.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pasteControl)

        NSLayoutConstraint.activate([
            pasteControl.leadingAnchor.constraint(equalTo: leadingAnchor),
            pasteControl.trailingAnchor.constraint(equalTo: trailingAnchor),
            pasteControl.topAnchor.constraint(equalTo: topAnchor),
            pasteControl.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        pasteControl.intrinsicContentSize
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        ClipboardTextExtractor.canExtractText(from: itemProviders)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        ClipboardTextExtractor.loadText(from: itemProviders) { [weak self] text in
            guard let text, !text.isEmpty else { return }
            self?.onPasteText?(text)
        }
    }
}

/// Native SwiftUI `PasteButton` chip for zero-prompt clipboard paste in terminal and draft toolbars.
/// Using SwiftUI's built-in `PasteButton` lets iOS/iPadOS negotiate the secure out-of-process slot
/// size and contrast automatically, avoiding the "Allow Paste" permission alert every time.
struct SecurePasteChip: View {
    var compact: Bool = true
    let onPaste: (String) -> Void

    var body: some View {
        PasteButton(supportedContentTypes: [.utf8PlainText, .plainText, .text, .url]) { providers in
            ClipboardTextExtractor.loadText(from: providers) { text in
                guard let text, !text.isEmpty else { return }
                onPaste(text)
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .controlSize(compact ? .small : .regular)
        .tint(Color(red: 0.22, green: 0.26, blue: 0.34))
        .accessibilityLabel("Paste from clipboard")
    }
}
