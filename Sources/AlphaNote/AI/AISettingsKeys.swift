import Foundation

enum AISettingsKeys {
    static let enabled = "aiEnabled"
    static let jevURL = "jevURL"
    static let jevDelaiMs = "jevDelaiMs"
    /// Exception au contrat JEV : l'IA peut rédiger une formule en mode math.
    static let formulaDraftEnabled = "aiFormulaDraftEnabled"
    /// Moteur des formules essayé en premier (`FormulaDraftFeature.Engine`).
    static let formulaEngine = "aiFormulaEngine"
    static let updateAppcastURL = "updateAppcastURL"

    /// Aucun serveur par défaut : l'utilisateur saisit le sien (une adresse
    /// privée par défaut viserait n'importe quelle machine qui la porte).
    static let jevURLDefault = ""
    static let jevDelaiMsDefault = 20_000
}
