import SwiftUI
import UIKit

/// Barre de commande : une demande en langage naturel (tapée ou dictée). Les
/// règles du code décident (calcul, liste, minuteur, rappel, recette) ; une
/// demande non reconnue va dans la note « Boîte de réception », et un modèle
/// peut seulement suggérer un mode (bouton « Appliquer : … » du message).
/// Même rôle que CommandField sur Android ; la dictée reprend le bouton micro
/// du premier essai iOS (PlainNoteView).
struct CommandBar: View {
    @EnvironmentObject private var store: NoteStore
    /// Augmente quand une note vocale démarre : la dictée en cours est
    /// abandonnée, ni affichée ni envoyée (comme sur le Mac).
    var abandonDictation = 0
    @StateObject private var speech = SpeechRecognizer()
    @State private var query = ""
    @State private var dictationCancelled = false
    @State private var showMicPermissionAlert = false
    /// Demande en cours, annulable par ✕.
    @State private var routeTask: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            if speech.isListening {
                HStack(spacing: 8) {
                    ProgressView().tint(.red)
                    Text("Écoute…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .transition(.opacity)
            }

            // L'heure du rappel manque : la barre demande (décision 8).
            if let choice = store.reminderChoice {
                ReminderChoiceView(choice: choice, onChoose: { choose($0, for: choice) },
                                   onDismiss: { store.dismissReminderChoice() })
                    .transition(.opacity)
            }

            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Palette.accent2Color)
                TextField("Demande : « 3 × 12 € », lien de recette…", text: $query)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("commandField")
                    .submitLabel(.send)
                    .onSubmit(submit)
                    .disabled(store.isAIProcessing)
                if store.isAIProcessing {
                    ProgressView()
                    // Serveur lent ou injoignable : on n'attend pas la fin du délai.
                    Button(action: cancel) {
                        Image(systemName: "xmark.circle.fill").font(.title2)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Annuler la demande")
                } else if !query.isEmpty, !speech.isListening {
                    Button(action: submit) {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("Envoyer la demande")
                }
                micButton
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Palette.fieldColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.lineColor))
        }
        .animation(.easeInOut(duration: 0.15), value: speech.isListening)
        .animation(.easeInOut(duration: 0.15), value: store.reminderChoice?.id)
        // Le brouillon change : la question ne vaut plus pour lui.
        .onChange(of: query) { _, draft in
            if let choice = store.reminderChoice, draft.trimmingCharacters(in: .whitespacesAndNewlines) != choice.question {
                store.dismissReminderChoice()
            }
        }
        // La barre disparaît (note fermée) : rien n'est créé.
        .onDisappear { store.dismissReminderChoice() }
        // Texte partiel affiché pendant la dictée ; envoi quand elle s'arrête.
        .onChange(of: speech.transcript) { _, newValue in
            if !newValue.isEmpty, !dictationCancelled { query = newValue }
        }
        .onChange(of: speech.isListening) { wasListening, isListening in
            if wasListening, AIStore.shouldSubmitDictation(isListening: isListening, draft: query,
                                                           isRouting: store.isAIProcessing, cancelled: dictationCancelled) {
                submit()
            }
        }
        // Une note vocale démarre : le micro est à elle, la dictée est
        // abandonnée sans rien envoyer.
        .onChange(of: abandonDictation) { _, _ in
            guard speech.isListening else { return }
            dictationCancelled = true
            query = ""
            speech.cancelListening()
        }
        // startListening() ne lève pas : les échecs arrivent par `error`.
        .onChange(of: speech.error != nil) { _, hasError in
            if hasError { showMicPermissionAlert = true }
        }
        .alert("Reconnaissance vocale", isPresented: $showMicPermissionAlert) {
            // Seul un refus d'accès se règle dans les Réglages.
            if case .notAuthorized? = speech.error {
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("Annuler", role: .cancel) { }
            } else {
                Button("OK", role: .cancel) { }
            }
        } message: {
            Text(speech.error?.errorDescription
                 ?? "AlphaNote a besoin d'accéder au microphone et à la reconnaissance vocale. Active ces permissions dans les Réglages.")
        }
    }

    private var micButton: some View {
        Button {
            if speech.isListening {
                speech.stopListening()
            } else {
                fieldFocused = false
                query = ""
                dictationCancelled = false
                Task {
                    try? await speech.startListening()
                    // Le même refus deux fois de suite (micro pris par une
                    // note vocale) ne change pas `error` : on le redit ici.
                    if speech.error != nil { showMicPermissionAlert = true }
                }
            }
        } label: {
            Image(systemName: speech.isListening ? "waveform.circle.fill" : "mic.fill")
                .font(.title2)
                .foregroundStyle(speech.isListening ? .red : Palette.accentColor)
                .symbolEffect(.pulse, isActive: speech.isListening)
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .disabled(store.isAIProcessing)
        .accessibilityLabel(speech.isListening ? "Arrêter l'écoute" : "Dictée vocale")
    }

    /// Une demande appliquée vide le champ ; sinon elle y reste, pour la
    /// corriger, et le message dit pourquoi rien n'a été écrit.
    private func submit() {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !store.isAIProcessing else { return }
        fieldFocused = false
        routeTask = Task {
            let result = await store.routeQuestion(question)
            guard !Task.isCancelled else { return }
            routeTask = nil
            // Rédaction : l'aperçu prend la suite.
            if result == .applied || result == .previewing { query = "" }
        }
    }

    /// Un choix de la question : le rappel est créé (« Annuler » 10 s), le champ se vide.
    private func choose(_ date: Date, for choice: AIStore.ReminderChoice) {
        Task {
            let result = await store.chooseReminderTime(date, expected: choice.id)
            if result == .applied { query = "" }
        }
    }

    private func cancel() {
        routeTask?.cancel()
        routeTask = nil
        store.cancelRouting()
    }
}

/// Message transitoire du NoteStore (mode choisi, synchro…), en bas d'écran,
/// avec ses boutons (« Annuler », « Appliquer : … » après une demande ⌘K).
struct ToastView: View {
    @EnvironmentObject private var store: NoteStore
    let toast: Toast

    var body: some View {
        HStack(spacing: 12) {
            Label(toast.text, systemImage: toast.symbol)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("toast")
            ForEach(toast.actions, id: \.self) { action in
                Button(action.label) { Task { await store.perform(action) } }
                    .font(.callout.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(action.isUndo ? "toastUndo" : "toastApplySuggestion")
            }
        }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
