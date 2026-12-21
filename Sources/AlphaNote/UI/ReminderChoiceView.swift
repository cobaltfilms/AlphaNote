import SwiftUI

/// La question de la barre ⌘K quand l'heure d'un rappel manque ou n'est pas
/// sûre (décision 8) : quelques heures, « Autre heure… », ou aujourd'hui /
/// dans une semaine. Un choix crée le rappel ; « Annuler » (ou Échap) ne crée
/// rien et garde le brouillon. Mac et iPhone ; même rôle que
/// ReminderChoiceRow sur Android.
struct ReminderChoiceView: View {
    let choice: AIStore.ReminderChoice
    let onChoose: (Date) -> Void
    let onDismiss: () -> Void

    @State private var showsPicker = false
    @State private var picked = Date()

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "bell")
                    .foregroundStyle(Palette.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.ask.prompt(now: now))
                        .font(.callout.weight(.semibold))
                    if !choice.ask.text.isEmpty {
                        Text(choice.ask.text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button("Annuler", action: onDismiss)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("reminderChoiceCancel")
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: choice.ask.kind == .time && labelsAreShort(now) ? 70 : 170))],
                      alignment: .leading, spacing: 6) {
                ForEach(choice.ask.options, id: \.self) { date in
                    Button(choice.ask.label(date, now: now)) { onChoose(date) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("reminderOption")
                }
                if choice.ask.other != nil {
                    Button("Autre heure…") {
                        picked = choice.ask.other ?? now
                        showsPicker.toggle()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("reminderOtherTime")
                }
            }

            if showsPicker {
                HStack {
                    DatePicker("Date et heure", selection: $picked, in: now..., displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                    Button("Créer le rappel") { onChoose(picked) }
                        .buttonStyle(.borderedProminent)
                        .disabled(picked <= Date())
                        .accessibilityIdentifier("reminderOtherConfirm")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.fieldColor))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.accentColor.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reminderChoice")
        .onChange(of: choice.id) { _, _ in showsPicker = false }
    }

    private func labelsAreShort(_ now: Date) -> Bool {
        choice.ask.options.allSatisfy { choice.ask.label($0, now: now).count <= 5 }
    }
}
