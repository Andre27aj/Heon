// Héon — extensions Chrome : ce que le moteur d'extensions d'Apple (WKWebExtension, celui de Safari) ne fournit pas.
// Une extension qui en dépend s'installe, mais la fonction concernée ne fait rien : Héon le dit au lieu de rester muet.
import Foundation

public enum ExtensionCompat {
    /// Permissions propres à Chrome → nom lisible.
    public static let chromeOnly: [(perm: String, label: String)] = [
        ("sidePanel", "panneau latéral"), ("debugger", "débogueur (pilotage des pages)"), ("offscreen", "documents hors écran"),
        ("tabGroups", "groupes d’onglets"), ("identity", "connexion au compte Google"), ("nativeMessaging", "échange avec une app du Mac"),
        ("tabCapture", "capture d’onglet"), ("desktopCapture", "capture d’écran"), ("pageCapture", "enregistrement de page"),
        ("proxy", "proxy"), ("privacy", "réglages de confidentialité"), ("contentSettings", "réglages par site"),
        ("fontSettings", "polices"), ("ttsEngine", "synthèse vocale"), ("gcm", "notifications push Google"),
        ("processes", "processus"), ("printerProvider", "imprimantes"), ("readingList", "liste de lecture"),
    ]
    /// Fonctions demandées par le manifeste que Héon n'a pas (noms lisibles, dans l'ordre de la liste).
    public static func missing(_ manifest: [String: Any]) -> [String] {
        let perms = Set((manifest["permissions"] as? [String] ?? []) + (manifest["optional_permissions"] as? [String] ?? []))
        return chromeOnly.filter { perms.contains($0.perm) }.map(\.label)
    }
    /// L'interface de l'extension vit dans le panneau latéral de Chrome (pas de fenêtre surgissante) : son icône ne peut rien ouvrir.
    public static func sidePanelOnly(_ manifest: [String: Any]) -> Bool {
        let perms = manifest["permissions"] as? [String] ?? []
        let popup = ((manifest["action"] ?? manifest["browser_action"]) as? [String: Any])?["default_popup"] as? String ?? ""
        return (perms.contains("sidePanel") || manifest["side_panel"] != nil) && popup.isEmpty
    }
}
