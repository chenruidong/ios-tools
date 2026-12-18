import CoreGraphics
import Foundation
import Vision

/// Off-main-thread Apple Vision OCR engine for extracting phone-fitted text from a cropped Mac window region.
enum VisionTextReaderService {
    static func recognizeText(
        in image: CGImage,
        cropRect: CGRect?,
        windowID: UInt32? = nil,
        appName: String,
        title: String,
        preferredKind: ReaderPresentationKind? = nil
    ) async -> ReadWindowResponse {
        await Task.detached(priority: .userInitiated) {
            let targetImage: CGImage
            if let cropRect, !cropRect.isNull, !cropRect.isEmpty {
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let clipped = cropRect.integral.intersection(bounds)
                if clipped.width >= 32, clipped.height >= 32, let cropped = image.cropping(to: clipped) {
                    targetImage = cropped
                } else {
                    targetImage = image
                }
            } else {
                targetImage = image
            }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.minimumTextHeight = 0.008
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = (preferredKind != .code)

            let handler = VNImageRequestHandler(cgImage: targetImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return ReadWindowResponse(
                    ok: false,
                    windowID: windowID,
                    appName: appName,
                    title: title,
                    source: .visionOCR,
                    kind: preferredKind ?? .document,
                    text: "",
                    message: "Text scan failed: \(error.localizedDescription)"
                )
            }

            let observations = request.results ?? []
            var fragments: [RecognizedTextFragment] = []
            fragments.reserveCapacity(observations.count)

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !str.isEmpty else { continue }
                // Keep ASCII operators even before code/document inference.
                if candidate.confidence < 0.35, str.count <= 2,
                   str.rangeOfCharacter(from: .alphanumerics) == nil,
                   !str.unicodeScalars.allSatisfy({ $0.isASCII || $0 == "•" || $0 == "→" }) {
                    continue
                }
                // Vision boundingBox uses bottom-left origin; flip Y to top-left origin for TextBlockFormatter.
                let box = obs.boundingBox
                let topLeftRect = CGRect(
                    x: box.origin.x,
                    y: max(0, 1.0 - box.origin.y - box.size.height),
                    width: box.size.width,
                    height: box.size.height
                )
                fragments.append(RecognizedTextFragment(text: str, normalizedRect: topLeftRect))
            }

            let rawText = fragments.map(\.text).joined(separator: "\n")
            let inferredKind = preferredKind ?? ReaderPresentationKind.infer(
                appName: appName,
                bundleID: nil,
                text: rawText
            )
            let formatted = TextBlockFormatter.format(fragments: fragments, kind: inferredKind)

            guard !formatted.isEmpty else {
                return ReadWindowResponse(
                    ok: false,
                    windowID: windowID,
                    appName: appName,
                    title: title,
                    source: .visionOCR,
                    kind: inferredKind,
                    text: "",
                    message: "No readable text detected in this area."
                )
            }

            return ReadWindowResponse(
                ok: true,
                windowID: windowID,
                appName: appName,
                title: title,
                source: .visionOCR,
                kind: inferredKind,
                text: formatted,
                truncated: false,
                capturedAt: Date(),
                message: nil
            )
        }.value
    }
}
