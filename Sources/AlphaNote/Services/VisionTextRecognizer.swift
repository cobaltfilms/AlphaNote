import Foundation
import ImageIO
import Vision

/// Reconnaissance du texte d'une image par Vision, sur l'appareil
/// (décision 10) : précise, langue détectée (français, anglais, néerlandais d'abord), correction de langue.
/// Rien ne part sur le réseau. Les tests utilisent un faux moteur.
struct VisionTextRecognizer: ImageTextRecognizing {
    /// Côté le plus long de l'image lue : assez pour du texte, sans charger une photo de 48 Mpx en entier.
    static let maxSide = 3_000
    static let preferredLanguages = ["fr-FR", "en-US", "nl-NL"]

    func recognize(_ imageData: Data) async -> String? {
        await Task.detached(priority: .utility) { Self.recognizeNow(imageData) }.value
    }

    private static func recognizeNow(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Français, anglais, néerlandais (Belgique) quand Vision les connaît ;
        // la langue est détectée d'abord (macOS 13, iOS 16 et plus).
        request.automaticallyDetectsLanguage = true
        let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
        let preferred = Self.preferredLanguages.filter { supported.isEmpty || supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
