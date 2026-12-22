import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Aperçu d'une rédaction demandée à la barre (décision 11) : le texte rendu,
/// le moteur qui l'a rédigé, et les choix. Rien n'est écrit sans « Remplacer
/// la note » ou « Insérer en dessous » (puis « Annuler » 10 s dans le toast).
/// Échap ou « Annuler » pendant la rédaction l'arrête : aucune écriture tardive.
/// Mac et iPhone.
struct WritingPreviewView: View {
    @EnvironmentObject private var store: NoteStore
    /// L'aperçu ouvert ; son état (rédaction, résultat, avis) est relu dans le store.
    let opened: AIStore.WritingPreview
    @State private var copied = false

    private var preview: AIStore.WritingPreview {
        if let live = store.writingPreview, live.id == opened.id { return live }
        return opened
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preview.request.label)
                    .font(.headline)
                Text("Note « \(preview.noteTitle.isEmpty ? "Sans titre" : preview.noteTitle) »")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let notice = preview.notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("writingNotice")
            }

            actions
        }
        .padding(18)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 360, idealHeight: 460)
        .onExitCommand { store.cancelWriting() }
        #endif
        .accessibilityIdentifier("writingPreview")
    }

    @ViewBuilder
    private var content: some View {
        switch preview.state {
        case .generating:
            VStack(spacing: 10) {
                ProgressView()
                Text("Rédaction en cours… Échap ou « Annuler » l'arrête, rien n'est écrit.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Rien n'a été rédigé — la note est inchangée.", systemImage: "xmark.circle")
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("writingFailure")
            }
        case let .deviceFailed(message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Apple Intelligence n'a pas pu rédiger — la note est inchangée.", systemImage: "xmark.circle")
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("writingFailure")
                Text("Le serveur JEV peut essayer. Rien ne lui a été envoyé : « Envoyer au serveur JEV » lui envoie le texte de cette note.")
                    .font(.callout)
            }
        case let .ready(result):
            VStack(alignment: .leading, spacing: 8) {
                Label("Rédigé par \(result.engineLabel) — à relire", systemImage: result.engine == .device ? "sparkles" : "server.rack")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("writingEngine")
                ScrollView {
                    Text(result.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 10) {
            Button("Annuler", role: .cancel) { store.cancelWriting() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("writingCancel")
            Spacer()
            if case .deviceFailed = preview.state {
                Button("Envoyer au serveur JEV") { store.sendWritingToServer(expected: preview.id) }
                    .accessibilityIdentifier("writingSendToServer")
            }
            if case let .ready(result) = preview.state {
                Button(copied ? "Copié" : "Copier") { copy(result.text) }
                    .accessibilityIdentifier("writingCopy")
                Button("Insérer en dessous") { store.applyWriting(.insertBelow, expected: preview.id) }
                    .accessibilityIdentifier("writingInsert")
                Button("Remplacer la note") { store.applyWriting(.replace, expected: preview.id) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("writingReplace")
            }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = true
    }
}

extension NoteStore {
    /// L'aperçu de rédaction, fermé par le glissement (iPhone) ou Échap : la rédaction s'arrête.
    var writingPreviewBinding: Binding<AIStore.WritingPreview?> {
        Binding(
            get: { self.writingPreview },
            set: { if $0 == nil, self.writingPreview != nil { self.cancelWriting() } }
        )
    }
}
