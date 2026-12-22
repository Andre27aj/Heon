// Héon — catalogue des extensions optionnelles : décrites ici, à un seul endroit (l'interface se construit à partir de cette liste).
// Trois états : disponible (pas ajoutée, aucun code dans les pages), active, en pause (ajoutée, réglages gardés, ne tourne pas).
// L'état est gardé dans addons.json : "modules": {"voiranime": "active", "deArrow": "paused"} ; absent = disponible.
// Les pages lisent toujours `enabled[id]` (vrai seulement si l'état est « active »).
import Foundation

public enum ModuleState: String, Sendable { case available, active, paused }

public struct CatalogModule: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    /// Texte français (passer par T() pour l'afficher).
    public let summary: String
    /// Sites où le module tourne (affichés tels quels ; « * » = tous les sites).
    public let sites: [String]
    /// Services externes contactés par le module (vide = aucun).
    public let services: [String]
    /// Script à part (Resources/modules/<fichier>), injecté seulement si le module est actif ; nil = module de page.js.
    public let script: String?
}

public enum Catalog {
    public static let modulesKey = "modules"

    public static let all: [CatalogModule] = [
        CatalogModule(id: "voiranime", name: "Voiranime+",
                      summary: "Thème sombre, grand lecteur, lecteur préféré retenu, ⇧← / ⇧→ pour changer d’épisode.",
                      sites: ["voiranime.*"], services: [], script: "voiranime.js"),
        CatalogModule(id: "languageTool", name: "LanguageTool",
                      summary: "Correcteur d’orthographe et de grammaire dans les champs de texte (pastille en bas à droite du champ). Jamais en navigation privée, ni dans les mots de passe ou les cartes.",
                      sites: ["*"], services: ["api.languagetool.org"], script: nil),
        CatalogModule(id: "deArrow", name: "DeArrow",
                      summary: "YouTube : titres et miniatures « putaclic » remplacés par ceux proposés par la communauté DeArrow.",
                      sites: ["youtube.com"], services: ["sponsor.ajay.app", "dearrow-thumb.ajay.app"], script: nil),
        CatalogModule(id: "ytDislikes", name: "Return YouTube Dislike",
                      summary: "YouTube : réaffiche le nombre de « je n’aime pas » à côté du bouton.",
                      sites: ["youtube.com"], services: ["returnyoutubedislikeapi.com"], script: nil),
        CatalogModule(id: "ytNoThumbs", name: "YouTube sans miniatures",
                      summary: "Titres seuls, sans aperçus ni écrans de fin.",
                      sites: ["youtube.com"], services: [], script: nil),
        CatalogModule(id: "ytNoShorts", name: "YouTube sans Shorts",
                      summary: "Retirés partout ; un lien /shorts/ s’ouvre en vidéo normale.",
                      sites: ["youtube.com"], services: [], script: nil),
        CatalogModule(id: "driveMov", name: "Aperçu des .mov sur Google Drive",
                      summary: "Les vidéos .mov (iPhone, HEVC, ProRes) se lisent directement, même quand Drive affiche « traitement en cours » ou « lecture impossible ».",
                      sites: ["drive.google.com"], services: ["drive.usercontent.google.com"], script: nil),
        CatalogModule(id: "explain", name: "Expliquer / traduire la sélection",
                      summary: "Un petit bouton près du texte sélectionné ; la réponse vient de l’IA réglée dans Héon.",
                      sites: ["*"], services: ["L’IA réglée dans Héon"], script: nil),
        CatalogModule(id: "linkPreview", name: "Aperçu des liens",
                      summary: "Garde ⇧ appuyé sur un lien pour voir un résumé de la page sans l’ouvrir ; le résumé vient de l’IA réglée dans Héon.",
                      sites: ["*"], services: ["L’IA réglée dans Héon"], script: nil),
    ]

    public static func module(_ id: String) -> CatalogModule? { all.first { $0.id == id } }
    public static let ids: Set<String> = Set(all.map(\.id))

    /// Valeurs par défaut jusqu'à la 1.0.61, pour une clé absente de `enabled` (très anciens addons.json).
    static let oldDefaults: [String: Bool] = ["voiranime": true, "deArrow": true, "ytDislikes": true, "ytNoThumbs": false, "ytNoShorts": false,
                                              "driveMov": true, "explain": true, "linkPreview": true, "languageTool": false]

    public static func states(_ j: [String: Any]) -> [String: ModuleState] {
        (j[modulesKey] as? [String: String] ?? [:]).compactMapValues(ModuleState.init(rawValue:))
    }

    /// Première ouverture avec le catalogue (pas de clé "modules") : un utilisateur existant ne perd rien.
    /// Ce qui était allumé reste actif ; LanguageTool seulement avec un consentement ("yes", voir AddonsMigration) ;
    /// Voiranime+ seulement si l'historique contient ce site (sinon disponible). Installation neuve (`fresh`) : tout disponible.
    /// Retour : true si `j` a changé.
    @discardableResult
    public static func migrate(_ j: inout [String: Any], fresh: Bool, visited: (String) -> Bool) -> Bool {
        guard j[modulesKey] == nil else { return false }
        var out: [String: String] = [:]
        if !fresh {
            let en = j["enabled"] as? [String: Bool] ?? [:]
            for m in all {
                let wasOn = en[m.id] ?? oldDefaults[m.id] ?? false
                let keep: Bool
                switch m.id {
                case "languageTool": keep = (j[AddonsMigration.consentKey] as? String) == "yes"
                case "voiranime": keep = wasOn && visited("voiranime.")
                default: keep = wasOn
                }
                if keep { out[m.id] = ModuleState.active.rawValue }
            }
        }
        j[modulesKey] = out
        return true
    }

    /// `enabled` lu par les pages : un module du catalogue n'est allumé que s'il est actif.
    public static func applyStates(_ j: [String: Any], to enabled: inout [String: Bool]) {
        let st = states(j)
        for id in ids { enabled[id] = st[id] == .active }
    }
}
