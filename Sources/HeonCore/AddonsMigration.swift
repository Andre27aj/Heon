// Héon — migrations de addons.json (réglages des addons), appliquées une seule fois au chargement.
import Foundation

public enum AddonsMigration {
    /// État du consentement LanguageTool, gardé dans addons.json (« languageToolConsent ») :
    /// "yes" (activé volontairement), "off" (désactivé), "notice" (désactivé par la migration, l'utilisateur n'est pas encore prévenu).
    public static let consentKey = "languageToolConsent"

    /// LanguageTool désactivé par défaut (le texte tapé part vers api.languagetool.org).
    /// Jusqu'à la 1.0.61, `save()` écrivait tous les interrupteurs : un `languageTool: true` enregistré ne veut donc pas dire
    /// que l'utilisateur l'a choisi. Sans marqueur, on le coupe et on pose le marqueur.
    /// Retour : true si `j` a changé (à enregistrer).
    @discardableResult
    public static func languageTool(_ j: inout [String: Any]) -> Bool {
        guard j[consentKey] == nil else { return false }
        var en = j["enabled"] as? [String: Bool] ?? [:]
        let wasOn = en["languageTool"] == true
        en["languageTool"] = false
        j["enabled"] = en
        j[consentKey] = wasOn ? "notice" : "off"
        return true
    }
}
