import Foundation

enum AISettingsKeys {
    static let enabled = "aiEnabled"
    static let jevURL = "jevURL"
    static let jevDelaiMs = "jevDelaiMs"
    /// Exception au contrat JEV : l'IA peut rédiger une formule en mode math.
    static let formulaDraftEnabled = "aiFormulaDraftEnabled"
    /// Moteur des formules essayé en premier (`FormulaDraftFeature.Engine`).
    static let formulaEngine = "aiFormulaEngine"
    /// Décision 5 : une demande qu'aucune règle ne reconnaît ne part vers
    /// JEV (pour une suggestion) que si ce réglage est activé. Défaut : non.
    static let sendUnrecognisedToJEV = "aiSendUnrecognisedToJEV"
    /// Décision 11 : traduire, résumer, réécrire la note sur demande ⌘K
    /// (`WritingFeature`). Défaut : oui (le moteur reste Apple Intelligence
    /// d'abord ; JEV seulement s'il est activé et configuré).
    static let writingEnabled = "aiWritingEnabled"
    static let updateAppcastURL = "updateAppcastURL"

    /// Aucun serveur par défaut : l'utilisateur saisit le sien (une adresse
    /// privée par défaut viserait n'importe quelle machine qui la porte).
    static let jevURLDefault = ""
    static let jevDelaiMsDefault = 20_000
}
