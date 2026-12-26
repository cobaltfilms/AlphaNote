import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Un moteur de compte rendu : relève une partie, condense des résumés.
/// Remplacé dans les tests, qui ne dépendent jamais du modèle réel.
struct MeetingModel: Sendable {
    enum Failure: Error, Equatable {
        /// La partie dépasse le contexte du modèle : elle est coupée en deux.
        case tooLong
        /// Cette partie seulement n'a pas pu être lue ; les autres le peuvent.
        case part(String)
        /// Plus rien ne marchera (serveur injoignable, moteur absent) : on s'arrête.
        case stop(String)
    }

    let engine: WritingFeature.Engine
    /// Taille d'une partie (plus petite dans les tests).
    var partScalars = MeetingReport.maxPartScalars
    /// Nom du modèle, quand le serveur le donne.
    let name: @Sendable () -> String?
    let part: @Sendable (String) async throws -> MeetingReport
    let condense: @Sendable (String) async throws -> String
}

/// Rédige le compte rendu d'une réunion (décision de Paul, 26 décembre 2026) :
/// sur l'appareil, d'office à la fin d'une réunion ; par le serveur JEV
/// seulement quand on appuie sur « Envoyer au serveur JEV ». Rien n'est écrit
/// dans la note sans « Ajouter à la note » dans l'aperçu.
enum MeetingReportWriter {
    static let automaticKey = "meetingReportAutomatic"
    static var isAutomatic: Bool { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }

    static let nothingMessage = "Le moteur n'a rien relevé dans cette réunion : rien n'est écrit."
    static let emptyMessage = "La réunion n'a pas de transcription : rien à résumer."

    struct Result: Equatable, Sendable {
        /// Le Markdown de l'aperçu, exactement ce qui s'écrira.
        let text: String
        /// Ce qu'il faut vérifier : parties non lues, nombres jamais entendus.
        let warnings: [String]
    }

    /// `progress` : parties lues, parties en tout.
    static func write(notes: String, transcript: String, model: MeetingModel,
                      progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> JEVOutcome<Result> {
        var queue = MeetingReport.parts(transcript: transcript, limit: model.partScalars)
        guard !queue.isEmpty else { return .erreur(emptyMessage) }
        var read: [MeetingReport] = []
        var unread: [String] = []
        var done = 0
        while !queue.isEmpty {
            if Task.isCancelled { return .erreur("Demande annulée.") }
            progress(done, done + queue.count)
            let part = queue.removeFirst()
            do {
                read.append(try await model.part(MeetingReport.input(part: part, notes: notes)).grounded(in: part))
            } catch MeetingModel.Failure.tooLong where part.unicodeScalars.count > 1_000 {
                queue = MeetingReport.split(part, limit: part.unicodeScalars.count / 2 + 1) + queue
                continue
            } catch let MeetingModel.Failure.stop(message) {
                return .erreur(message)
            } catch let MeetingModel.Failure.part(message) {
                unread.append("\(place(of: part)) : \(message)")
            } catch {
                unread.append("\(place(of: part)) : le moteur n'a pas terminé sa réponse.")
            }
            done += 1
        }
        guard !read.isEmpty else { return .erreur(unread.first ?? nothingMessage) }
        progress(done, done)
        let summary = await condensed(read.map(\.summary).filter { !$0.isEmpty }, model: model)
        if Task.isCancelled { return .erreur("Demande annulée.") }
        let report = MeetingReport.merged(read, summary: summary)
        guard !report.isEmpty else { return .erreur(nothingMessage) }

        let engine = model.engine.label + (model.name().map { " — \($0)" } ?? "")
        var text = report.markdown(engine: engine)
        if !unread.isEmpty {
            text += "\n\n*Incomplet : \(unread.count) partie\(unread.count > 1 ? "s" : "") sur \(done) n'\(unread.count > 1 ? "ont" : "a") pas été lue\(unread.count > 1 ? "s" : "").*"
        }
        var warnings = unread.map { "Partie non lue — \($0)" }
        // Ni le nom du moteur (« 32b ») d'un côté, ni les horodatages de l'autre :
        // personne ne les a dits.
        let said = transcript.replacingOccurrences(of: #"(?m)^\[[0-9:]+\]"#, with: "", options: .regularExpression)
        let numbers = MeetingReport.unheardNumbers(in: report.markdown(engine: ""), source: notes + "\n" + said)
        if !numbers.isEmpty {
            warnings.append("À vérifier, jamais entendu tel quel : \(numbers.joined(separator: ", ")).")
        }
        // Dernier garde-fou, celui de la rédaction : aucune ligne ne pilote la note.
        switch WritingFeature.shown(text, input: "") {
        case let .ok(shown): return .ok(Result(text: shown, warnings: warnings))
        case let .erreur(message): return .erreur(message)
        }
    }

    /// « à partir de 12:30 ».
    private static func place(of part: String) -> String {
        guard let range = part.range(of: #"(?<=^\[)[0-9:]+(?=\])"#, options: .regularExpression) else { return "suite" }
        return "à partir de \(part[range])"
    }

    /// Un seul résumé à partir de ceux des parties. Si le moteur n'y arrive
    /// pas, ils restent bout à bout : rien ne se perd.
    private static func condensed(_ summaries: [String], model: MeetingModel) async -> String {
        var current = summaries
        while current.count > 1 {
            let groups = MeetingReport.split(current.joined(separator: "\n"), limit: MeetingReport.maxSummaryScalars)
            guard groups.count < current.count else { break }
            var next: [String] = []
            for group in groups {
                guard !Task.isCancelled, let text = try? await model.condense(group), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return current.joined(separator: " ")
                }
                next.append(ExternalText.cleanedLines(text).joined(separator: " "))
            }
            current = next
        }
        return current.joined(separator: " ")
    }
}

// MARK: - Apple Intelligence, sur l'appareil

extension MeetingModel {
    static var isDeviceAvailable: Bool { AppleFormulaDrafter.isAvailable }

    /// `SystemLanguageModel.default` seulement, jamais Private Cloud Compute.
    static let device = MeetingModel(
        engine: .device,
        name: { nil },
        part: { text in
            #if canImport(FoundationModels)
            if #available(macOS 26.0, iOS 26.0, *) {
                do {
                    let session = LanguageModelSession(model: .default, instructions: MeetingReport.partPrompt)
                    let read = try await session.respond(to: text, generating: GeneratedMeetingPart.self,
                                                         options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 1_500)).content
                    return MeetingReport(
                        summary: read.resume, decisions: read.decisions,
                        tasks: read.taches.map { .init(who: $0.qui, what: $0.quoi, due: $0.echeance, at: $0.moment) },
                        questions: read.questions.filter { MeetingReport.isOpen(answer: $0.reponse) }.map(\.question)
                    ).cleaned
                } catch let error as LanguageModelSession.GenerationError {
                    switch error {
                    // Une réponse coupée avant la fin ne se lit pas : la partie est relue en deux.
                    case .exceededContextWindowSize, .decodingFailure: throw Failure.tooLong
                    case .guardrailViolation, .refusal: throw Failure.part("Apple Intelligence a refusé de lire ce passage.")
                    case .unsupportedLanguageOrLocale: throw Failure.part("Apple Intelligence ne prend pas en charge cette langue.")
                    case .assetsUnavailable: throw Failure.stop("Apple Intelligence n'est pas prêt sur cet appareil.")
                    default: throw Failure.part("Apple Intelligence n'a pas pu lire ce passage (\(error.localizedDescription))")
                    }
                } catch let failure as Failure {
                    throw failure
                } catch is CancellationError {
                    throw Failure.stop("Demande annulée.")
                } catch {
                    // « GeneratedContent does not contain… » : réponse coupée, elle aussi.
                    throw Failure.tooLong
                }
            }
            #endif
            throw Failure.stop("Apple Intelligence n'est pas disponible sur cet appareil.")
        },
        condense: { text in
            switch await AppleWriter.write(instructions: MeetingReport.condensePrompt, text: text) {
            case let .ok(summary): return summary
            case let .erreur(message): throw Failure.part(message)
            }
        }
    )
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedMeetingPart {
    @Guide(description: "Deux à quatre phrases sur ce dont on parle.")
    var resume: String
    // Bornées : sans limite, le modèle s'emballe et sa réponse est coupée
    // (6 fois sur 6 sur une vraie réunion, 26 décembre 2026).
    @Guide(description: "Ce qui est décidé ou validé, une phrase complète chacune.", .maximumCount(8))
    var decisions: [String]
    @Guide(description: "Ce que quelqu'un s'engage à faire ou doit faire après la réunion.", .maximumCount(10))
    var taches: [GeneratedMeetingTask]
    @Guide(description: "Les questions importantes posées pendant la réunion, avec leur réponse.", .maximumCount(6))
    var questions: [GeneratedMeetingQuestion]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedMeetingTask {
    @Guide(description: "Ce qu'il faut faire, en quelques mots, verbe à l'infinitif.")
    var quoi: String
    @Guide(description: "L'heure entre crochets de la ligne où quelqu'un prend la tâche ou la reçoit, par exemple 4:23.")
    var moment: String
    @Guide(description: "La personne qui s'engage (le nom écrit devant « : » sur sa ligne) ou à qui on la confie ; chaîne vide si on ne sait pas.")
    var qui: String
    @Guide(description: "Pour quand ; chaîne vide si ce n'est pas dit.")
    var echeance: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedMeetingQuestion {
    @Guide(description: "La question posée.")
    var question: String
    @Guide(description: "La réponse donnée plus loin dans le texte ; chaîne vide si personne n'y répond.")
    var reponse: String
}
#endif

// MARK: - Serveur JEV

extension MeetingModel {
    /// `POST /v1/chat/completions`, comme la rédaction : même règle du http,
    /// même jeton. La transcription n'y part que sur « Envoyer au serveur JEV ».
    static func server(_ config: JEVConfig, transport: JEVTransport = URLSessionJEVTransport()) -> MeetingModel {
        let seen = ModelName()
        @Sendable func ask(_ instructions: String, _ text: String) async throws -> String {
            switch await WritingFeature.chat(instructions: instructions, text: text, config: config, transport: transport) {
            case let .ok(reply):
                seen.value = reply.model
                return reply.content
            case let .erreur(message):
                throw Failure.stop(message)
            }
        }
        return MeetingModel(
            engine: .server,
            name: { seen.value },
            part: { text in
                let reply = try await ask(MeetingReport.partPrompt + "\n" + MeetingReport.jsonShape, text)
                guard let report = MeetingReport.parse(reply) else { throw Failure.part("réponse du serveur illisible.") }
                return report
            },
            condense: { text in
                let reply = try await ask(MeetingReport.condensePrompt, text)
                    .replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
                guard !reply.contains("<think>") else { throw Failure.part(WritingFeature.reasoningOnlyMessage) }
                return reply
            }
        )
    }

    private final class ModelName: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        var value: String? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}
