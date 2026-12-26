import SwiftUI

/// Bandeau affiché pendant l'enregistrement d'une note vocale : durée, texte
/// transcrit au fil de la voix, arrêt et abandon. Partagé macOS / iOS.
struct VoiceRecordingBanner: View {
    @ObservedObject var recorder: VoiceNoteRecorder
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative, isActive: true)
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    Text(VoiceNotePlayer.clock(recorder.startedAt.map { context.date.timeIntervalSince($0) } ?? 0))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textColor)
                }
                Text("Note vocale en cours")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryColor)
                Spacer(minLength: 8)
                Button("Annuler", action: onCancel)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryColor)
                Button(action: onStop) {
                    Label("Terminer", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.red))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voiceNoteStop")
            }
            if let issue = recorder.transcriptionIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryColor)
            } else {
                Text(recorder.transcript.isEmpty ? "Parle : le texte apparaît ici." : recorder.transcript)
                    .font(.system(size: 12))
                    .foregroundStyle(recorder.transcript.isEmpty ? Palette.secondaryColor : Palette.textColor)
                    .lineLimit(3)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.fieldColor)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.lineColor).frame(height: 1) }
    }
}

/// Les notes vocales d'une note : une rangée par enregistrement (lecture,
/// durée, suppression). Un fichier absent a été enregistré sur un autre
/// appareil et n'est pas encore arrivé par la synchro Nextcloud. Supprimer un
/// enregistrement se confirme, comme sur Android : sans synchro, il n'en
/// existe aucune autre copie.
struct VoiceNoteStrip: View {
    let noteUUID: String
    let names: [String]
    @ObservedObject var player: VoiceNotePlayer
    /// Les enregistrements qui ont une transcription horodatée : des réunions.
    var meetings: Set<String> = []
    /// Transcrire un enregistrement qui ne l'est pas ; nil : pas sur cet appareil.
    var onTranscribe: ((String) -> Void)?
    let onDelete: (String) -> Void

    @State private var pendingDelete: String?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(names.enumerated()), id: \.element) { index, name in
                row(name: name, number: index + 1)
            }
        }
        .background(Palette.windowColor)
        .overlay(alignment: .top) { Rectangle().fill(Palette.lineColor).frame(height: 1) }
        .alert("Supprimer cet enregistrement ?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { name in
            Button("Supprimer", role: .destructive) {
                if let url = NoteAttachments.fileURL(noteUUID: noteUUID, name: name), player.playingURL == url { player.stop() }
                pendingDelete = nil
                onDelete(name)
            }
            Button("Annuler", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text(pendingDelete.map(meetings.contains) == true ? "La transcription et le compte rendu restent." : "Le texte transcrit reste dans la note.")
        }
    }

    private func row(name: String, number: Int) -> some View {
        // nil : identifiant ou nom refusé (voir NoteAttachments.fileURL) — la
        // rangée s'affiche comme un enregistrement absent.
        let url = NoteAttachments.fileURL(noteUUID: noteUUID, name: name)
        let duration = url.flatMap { VoiceNotePlayer.duration(of: $0) }
        let playing = url != nil && player.playingURL == url
        return HStack(spacing: 10) {
            Button { if let url { player.toggle(url) } } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(duration == nil ? Palette.secondaryColor.opacity(0.4) : Palette.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(duration == nil)
            .accessibilityLabel(playing ? "Arrêter la lecture" : "Écouter la note vocale \(number)")

            Text((meetings.contains(name) ? "Réunion" : "Note vocale") + (names.count > 1 ? " \(number)" : ""))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.textColor)
            Text(duration.map(VoiceNotePlayer.clock) ?? "Enregistrée sur un autre appareil")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryColor)
            Spacer(minLength: 8)
            if let onTranscribe, duration != nil, !meetings.contains(name) {
                Button { onTranscribe(name) } label: {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.secondaryColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Transcrire comme une réunion")
                #if os(macOS)
                .help("Transcrire comme une réunion : texte horodaté, puis compte rendu")
                #endif
            }
            Button { pendingDelete = name } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.secondaryColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Supprimer l'enregistrement")
            #if os(macOS)
            .help("Supprimer l'enregistrement (le texte transcrit reste dans la note)")
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}
