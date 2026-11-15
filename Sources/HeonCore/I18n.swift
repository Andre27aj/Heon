// Héon — traduction. Les textes sont écrits en français dans le code : T("Nouvel onglet").
// En anglais, ils passent par le dictionnaire Resources/en.json (français → anglais, avec {0}, {1}… pour les valeurs).
import Foundation

public enum I18n {
    public private(set) static var lang = "fr"
    nonisolated(unsafe) static var dict: [String: String] = [:]

    /// pref : auto | fr | en. « auto » suit la langue du Mac.
    public static func setup(pref: String, dictionaryURL: URL?) {
        let sys = (Locale.preferredLanguages.first ?? "fr").lowercased().hasPrefix("fr") ? "fr" : "en"
        lang = pref == "fr" || pref == "en" ? pref : sys
        if lang == "en", let u = dictionaryURL, let d = try? Data(contentsOf: u),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] {
            dict = j
        } else {
            dict = [:]
        }
    }
    public static func setDictionary(_ d: [String: String], lang l: String) { dict = d; lang = l }
    public static var locale: Locale { Locale(identifier: lang == "en" ? "en_US" : "fr_FR") }
}

/// Traduit un texte français. Les valeurs se placent avec {0}, {1}… : T("{0} onglets", n).
public func T(_ s: String, _ vals: Any...) -> String {
    var out = I18n.dict[s] ?? s
    for (i, v) in vals.enumerated() { out = out.replacingOccurrences(of: "{\(i)}", with: "\(v)") }
    return out
}
