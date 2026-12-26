import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Les vues des réunions (docs/REUNIONS.md), Mac et iPhone : le départ, le
/// bandeau pendant, la rangée sous la note, la transcription, l'aperçu du
/// compte rendu.

// MARK: - Avant

/// « Réunion » : la langue, où elle va, le son du Mac, ou un fichier à importer.
struct MeetingStartSheet: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject var controller = MeetingController.shared
    /// La note ouverte ; nil : la réunion va dans une nouvelle note.
    let note: Note?
    let onClose: () -> Void

    static let systemAudioKey = "meetingSystemAudio"

    @AppStorage(MeetingSpeech.localeKey) private var storedLocale = ""
    @AppStorage(MeetingStartSheet.systemAudioKey) private var withSystemAudio = true
    @AppStorage(MeetingVoices.enabledKey) private var separatesVoices = true
    @State private var locale = MeetingSpeech.preferredLocale
    @State private var locales: [String] = []
    @State private var hasLoaded = false
    @State private var inNewNote = false
    @State private var isStarting = false
    @State private var isImporting = false
    @State private var failure: String?

    private var refusal: String? { note.map(MeetingController.refusal(for:)) ?? "Aucune note ouverte." }

    var body: some View {
        Form {
            Section {
                if locales.isEmpty, hasLoaded {
                    Label(MeetingSpeech.tooOld, systemImage: "info.circle").font(.callout)
                } else if hasLoaded {
                    Picker("Langue parlée", selection: $locale) {
                        ForEach(locales, id: \.self) { Text(MeetingSpeech.name(of: $0)).tag($0) }
                    }
                    .accessibilityIdentifier("meetingLocale")
                }
                if refusal == nil {
                    Picker("Dans", selection: $inNewNote) {
                        Text("Cette note").tag(false)
                        Text("Une nouvelle note").tag(true)
                    }
                } else {
                    LabeledContent("Dans", value: "Une nouvelle note")
                }
                #if os(macOS)
                Toggle("Enregistrer aussi le son du Mac (visioconférence)", isOn: $withSystemAudio)
                    .disabled(!SystemAudioTap.isSupported)
                #endif
                Toggle("Distinguer les voix", isOn: $separatesVoices)
                    .disabled(!MeetingVoices.isSupported || locales.isEmpty)
            } header: {
                Text("Nouvelle réunion").font(.headline)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    #if os(macOS)
                    Text(SystemAudioTap.isSupported
                         ? "macOS demande l'autorisation la première fois. Avec un casque, « Moi » et « Les autres » sont mieux séparés."
                         : "Le son du Mac demande macOS 14.4 : seul le micro sera enregistré.")
                    #else
                    Text("Le micro entend la pièce. iOS ne laisse pas enregistrer le son d'un appel ou d'une autre app.")
                    #endif
                    Text(MeetingVoices.isSupported
                         ? "Les voix sont distinguées à la fin, sur l'appareil, puis tu leur donnes un nom. La première fois, 21 Mo de modèles sont téléchargés de huggingface.co."
                         : "Distinguer les voix demande macOS 15.")
                    Text("L'enregistrement et la transcription restent sur l'appareil ; l'audio suit la note par Nextcloud si la synchro est active.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section {
                Label("Préviens les participants que tu enregistres et demande leur accord.", systemImage: "person.2.badge.gearshape")
                    .font(.callout)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("meetingFailure")
                }
            }
            #if os(iOS)
            Section { actions }
            #endif
        }
        .formStyle(.grouped)
        #if os(macOS)
        .safeAreaInset(edge: .bottom) { HStack(spacing: 10) { actions }.padding(16) }
        .frame(width: 460, height: 480)
        .onExitCommand(perform: onClose)
        #endif
        .task {
            locales = await MeetingSpeech.availableLocales()
            hasLoaded = true
            // « fr-FR » du système et « fr-BE » proposé : même langue.
            if !locales.contains(locale), let same = locales.first(where: { Self.language($0) == Self.language(locale) }) ?? locales.first {
                locale = same
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio, .mpeg4Movie, .quickTimeMovie]) { result in
            if case let .success(url) = result { importFile(url) }
        }
    }

    private static func language(_ id: String) -> String? { Locale(identifier: id).language.languageCode?.identifier }

    @ViewBuilder
    private var actions: some View {
        Button("Importer un fichier audio…") { isImporting = true }
            .accessibilityIdentifier("meetingImport")
        #if os(macOS)
        Spacer()
        Button("Annuler", role: .cancel, action: onClose)
            .keyboardShortcut(.cancelAction)
        #endif
        Button(isStarting ? "Démarrage…" : "Enregistrer") { start() }
            .keyboardShortcut(.defaultAction)
            .disabled(isStarting)
            .accessibilityIdentifier("meetingStart")
    }

    /// La note choisie, ou une nouvelle, qui s'ouvre.
    private func target() -> Note? {
        storedLocale = locale
        if refusal == nil, !inNewNote { return note }
        return store.addNote()
    }

    private func start() {
        guard let target = target() else { return }
        isStarting = true
        failure = nil
        Task {
            failure = await controller.start(in: target, store: store, locale: locale, withSystemAudio: withSystemAudio)
            isStarting = false
            if failure == nil { onClose() }
        }
    }

    private func importFile(_ url: URL) {
        guard let target = target() else { return }
        onClose()
        Task { await controller.importAudio(url, into: target, store: store, locale: locale) }
    }
}

// MARK: - Pendant

/// Le bandeau d'une réunion qui s'enregistre, sur toutes les notes : elle
/// continue quand on en ouvre une autre.
struct MeetingBanner: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject var controller = MeetingController.shared
    @ObservedObject var recorder = MeetingController.shared.recorder
    @State private var confirmsAbandon = false

    private var note: Note? {
        controller.recordingNoteUUID.flatMap { uuid in store.notes.first { $0.uuid == uuid } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "person.wave.2.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative, isActive: true)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(MeetingTranscript.clock(recorder.startedAt.map { context.date.timeIntervalSince($0) } ?? 0))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textColor)
                }
                if let note, note.id != store.currentNote?.id {
                    Button("Réunion dans « \(note.effectiveTitle) »") { if let id = note.id { store.selectNote(id: id) } }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.accentColor)
                        .lineLimit(1)
                } else {
                    Text("Réunion en cours").font(.system(size: 12)).foregroundStyle(Palette.secondaryColor)
                }
                Spacer(minLength: 8)
                Button("Abandonner") { confirmsAbandon = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryColor)
                Button { controller.finish() } label: {
                    Label("Terminer", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.red))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("meetingStop")
            }
            ForEach(Self.issues(mic: recorder.mic, system: recorder.system, seconds: recorder.startedAt.map { -$0.timeIntervalSinceNow } ?? 0), id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryColor)
            }
            Text(liveText)
                .font(.system(size: 12))
                .foregroundStyle(recorder.live.isEmpty ? Palette.secondaryColor : Palette.textColor)
                .lineLimit(3)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.fieldColor)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.lineColor).frame(height: 1) }
        .alert("Abandonner la réunion ?", isPresented: $confirmsAbandon) {
            Button("Abandonner", role: .destructive) { controller.abandon() }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text("L'enregistrement est supprimé, rien n'est gardé. Les notes que tu as écrites restent.")
        }
    }

    private var liveText: String {
        if recorder.isPreparingLanguage { return "Téléchargement du modèle de langue… Le son est déjà enregistré." }
        if let issue = recorder.transcriptionIssue { return issue }
        return recorder.live.isEmpty ? "Écris tes notes pendant ce temps : elles guident le compte rendu." : recorder.live
    }

    /// Ce qui manque à l'enregistrement. Un silence du Mac n'est dit qu'après
    /// 20 s : une réunion commence souvent avant que quelqu'un parle.
    static func issues(mic: MeetingRecorder.Source, system: MeetingRecorder.Source, seconds: TimeInterval) -> [String] {
        var issues: [String] = []
        if case let .failed(message) = mic { issues.append(message) }
        if mic == .silent, seconds > 20 { issues.append("Le micro ne donne aucun son.") }
        if case let .failed(message) = system { issues.append(message) }
        if system == .silent, seconds > 20 {
            issues.append("Rien ne vient du Mac. Si quelqu'un parle, autorise AlphaNote dans Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio du système.")
        }
        return issues
    }
}

// MARK: - Après, sous la note

/// Ce qui se fait dans la note, sa transcription et son compte rendu.
struct MeetingStrip: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject var controller = MeetingController.shared
    let note: Note
    @State private var showsTranscript = false

    var body: some View {
        let phase = controller.phases[note.uuid]
        let names = NoteAttachments.transcriptNames(in: note.content)
        if phase != nil || !names.isEmpty {
            HStack(spacing: 14) {
                if let phase {
                    ProgressView().controlSize(.small)
                    Text(phase.label)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Palette.secondaryColor)
                    if controller.isWriting(note.uuid) {
                        Button("Arrêter") { controller.cancelReport(noteUUID: note.uuid) }
                    }
                }
                Spacer(minLength: 0)
                if !names.isEmpty {
                    Button { showsTranscript = true } label: { Label("Transcription", systemImage: "text.quote") }
                        .accessibilityIdentifier("meetingTranscript")
                    if phase == nil { reportButton }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.accentColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Palette.windowColor)
            .overlay(alignment: .top) { Rectangle().fill(Palette.lineColor).frame(height: 1) }
            .sheet(isPresented: $showsTranscript) {
                MeetingTranscriptSheet(note: note) { showsTranscript = false }.environmentObject(store)
            }
        }
    }

    @ViewBuilder
    private var reportButton: some View {
        if let report = controller.reports[note.uuid] {
            Button { controller.presented = report } label: { Label("Voir le compte rendu", systemImage: "text.badge.checkmark") }
                .accessibilityIdentifier("meetingReport")
        } else if MeetingModel.isDeviceAvailable {
            Button { controller.writeReport(noteUUID: note.uuid, with: .device, store: store) } label: {
                Label("Compte rendu", systemImage: "sparkles")
            }
            .accessibilityIdentifier("meetingReport")
        } else if controller.hasServer {
            // Le libellé dit que la transcription part.
            Button { controller.writeReport(noteUUID: note.uuid, with: .server, store: store) } label: {
                Label("Compte rendu : envoyer au serveur JEV", systemImage: "server.rack")
            }
            .accessibilityIdentifier("meetingReport")
        }
    }
}

// MARK: - Transcription

struct MeetingTranscriptSheet: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject var controller = MeetingController.shared
    let note: Note
    let onClose: () -> Void

    @State private var query = ""
    @State private var copied = false
    @State private var locales: [String] = []
    /// La voix à nommer : son numéro, et la transcription où elle parle.
    @State private var naming: (voice: Int, transcript: String)?
    @State private var newName = ""

    var body: some View {
        let note = store.notes.first { $0.uuid == self.note.uuid } ?? self.note
        let read = controller.transcripts(in: note, root: store.attachmentsRoot)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Transcription").font(.headline)
                Text("« \(note.effectiveTitle) » — faite sur l'appareil, à relire : noms propres et chiffres surtout.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Rechercher dans la transcription", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if read.isEmpty {
                        Text("Le fichier de transcription n'est pas encore sur cet appareil : il arrive par la synchro Nextcloud.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(read, id: \.name) { item in
                        ForEach(Array(Self.found(query, in: item.transcript.paragraphs).enumerated()), id: \.offset) { _, paragraph in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(MeetingTranscript.clock(paragraph.start)).monospacedDigit().foregroundStyle(.secondary)
                                    if let label = item.transcript.label(paragraph) {
                                        if let voice = paragraph.voice {
                                            Button {
                                                newName = item.transcript.voices?[String(voice)] ?? ""
                                                naming = (voice, item.name)
                                            } label: { Label(label, systemImage: "pencil").labelStyle(.titleAndIcon) }
                                                .buttonStyle(.plain)
                                                .foregroundStyle(SpeakerColor.voice(voice))
                                                .accessibilityHint("Donner un nom à cette voix")
                                        } else {
                                            Text(label).foregroundStyle(paragraph.who == .me ? SpeakerColor.me : SpeakerColor.others)
                                        }
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                Text(paragraph.text).textSelection(.enabled)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            HStack(spacing: 10) {
                if let first = read.first, !locales.isEmpty, controller.phases[note.uuid] == nil {
                    Menu("Retranscrire en…") {
                        ForEach(locales, id: \.self) { locale in
                            Button(MeetingSpeech.name(of: locale)) {
                                onClose()
                                Task { await controller.transcribe(first.transcript.audio, in: note, store: store, locale: locale) }
                            }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                Button(copied ? "Copié" : "Tout copier") {
                    MeetingClipboard.copy(read.map(\.transcript.plainText).joined(separator: "\n\n"))
                    copied = true
                }
                .disabled(read.isEmpty)
                Button("Fermer", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 560)
        #endif
        .task { locales = await MeetingSpeech.availableLocales() }
        .alert("Qui est-ce ?", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Prénom", text: $newName)
            Button("Enregistrer") {
                if let naming { controller.rename(voice: naming.voice, to: newName, transcript: naming.transcript, in: note, store: store) }
                naming = nil
            }
            Button("Annuler", role: .cancel) { naming = nil }
        } message: {
            Text("Le nom remplace « Voix \(naming?.voice ?? 1) » partout dans cette transcription, et dans le prochain compte rendu.")
        }
    }

    private enum SpeakerColor {
        static let me = Palette.accentColor
        static let others = Color.secondary
        static func voice(_ number: Int) -> Color { [.blue, .orange, .purple, .green, .pink, .teal][(number - 1) % 6] }
    }

    static func found(_ query: String, in paragraphs: [MeetingTranscript.Segment]) -> [MeetingTranscript.Segment] {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return paragraphs }
        return paragraphs.filter { $0.text.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

enum MeetingClipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

// MARK: - Compte rendu

/// L'aperçu : rien n'est écrit sans « Ajouter à la note ». Fermé, il se
/// retrouve sous la note (« Voir le compte rendu »).
struct MeetingReportSheet: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject var controller = MeetingController.shared
    let report: MeetingController.Report
    @State private var copied = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compte rendu de la réunion").font(.headline)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            if report.engine == .device, controller.hasServer {
                HStack {
                    Text("Pas convaincant ? Le serveur JEV peut le refaire : la transcription et tes notes lui sont envoyées.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Envoyer au serveur JEV") { controller.writeReport(noteUUID: report.noteUUID, with: .server, store: store) }
                        .accessibilityIdentifier("meetingSendToServer")
                }
            }
            HStack(spacing: 10) {
                Button("Fermer", role: .cancel) { controller.presented = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if case let .ok(result) = report.outcome {
                    Button(copied ? "Copié" : "Copier") { MeetingClipboard.copy(result.text); copied = true }
                    Button("Ajouter à la note") { failure = controller.add(report, store: store) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("meetingAdd")
                } else {
                    Button("Réessayer") { controller.writeReport(noteUUID: report.noteUUID, with: report.engine, store: store) }
                }
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 640, minHeight: 420, idealHeight: 580)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch report.outcome {
        case let .ok(result):
            VStack(alignment: .leading, spacing: 8) {
                Label("Rédigé par \(report.engine.label). Il peut se tromper, même sur une décision : à relire avant de l'envoyer.",
                      systemImage: report.engine == .device ? "sparkles" : "server.rack")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach(result.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                MarkdownNoteView(text: result.text, fontSize: 13) { _ in }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        case let .erreur(message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Pas de compte rendu. La note est inchangée.", systemImage: "xmark.circle").font(.callout.weight(.semibold))
                Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

/// Les feuilles des réunions, posées une fois sur l'écran des notes.
struct MeetingSheets: ViewModifier {
    @Binding var isStarting: Bool
    @ObservedObject var controller = MeetingController.shared
    let store: NoteStore

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isStarting) {
                MeetingStartSheet(note: store.currentNote) { isStarting = false }
                    .environmentObject(store)
                    #if os(iOS)
                    .presentationDetents([.medium, .large])
                    #endif
            }
            .sheet(item: $controller.presented) { report in
                MeetingReportSheet(report: report).environmentObject(store)
            }
    }
}
