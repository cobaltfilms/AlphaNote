import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Rédaction (traduire, résumer, réécrire, corriger) par le modèle d'Apple
/// Intelligence, sur l'appareil seulement (`SystemLanguageModel.default`,
/// comme les formules : jamais Private Cloud Compute). La disponibilité est
/// celle d'`AppleFormulaDrafter`. La consigne est celle de `WritingRequest`,
/// la même que pour le serveur JEV.
enum AppleWriter {
    static func write(instructions: String, text: String) async -> JEVOutcome<String> {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard AppleFormulaDrafter.isAvailable else {
                return .erreur("Apple Intelligence n'est pas disponible sur cet appareil.")
            }
            do {
                let session = LanguageModelSession(model: .default, instructions: instructions)
                let response = try await session.respond(to: text, options: GenerationOptions(temperature: 0))
                return .ok(response.content)
            } catch is CancellationError {
                return .erreur("Demande annulée.")
            } catch let error as LanguageModelSession.GenerationError {
                switch error {
                case .exceededContextWindowSize:
                    return .erreur("Texte trop long pour Apple Intelligence sur l'appareil.")
                case .guardrailViolation:
                    return .erreur("Apple Intelligence a refusé de traiter ce texte.")
                case .unsupportedLanguageOrLocale:
                    return .erreur("Apple Intelligence ne prend pas en charge cette langue.")
                default:
                    return .erreur("Apple Intelligence n'a pas pu rédiger le texte.")
                }
            } catch {
                return .erreur("Apple Intelligence n'a pas pu rédiger le texte.")
            }
        }
        #endif
        return .erreur("Apple Intelligence n'est pas disponible sur cet appareil.")
    }
}
