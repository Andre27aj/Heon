// Héon — restes du bloqueur : WebKit compile une liste dans un fichier temporaire (« ContentRuleList » + 6 caractères)
// puis le renomme. Si l'app est quittée pendant la compilation, le fichier (≈ 10 Mo) reste là pour toujours.
import Foundation

public enum RuleListLeftovers {
    public static func isLeftover(_ name: String) -> Bool {
        name.range(of: "^ContentRuleList[A-Za-z0-9]{6}$", options: .regularExpression) != nil
    }
    /// Supprime les restes de plus d'un jour (une compilation en cours n'est jamais touchée). Rend le nombre supprimé.
    @discardableResult
    public static func clean(_ dir: URL, now: Date = Date()) -> Int {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        var n = 0
        for f in files where isLeftover(f.lastPathComponent) {
            guard let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true,
                  let d = v.contentModificationDate, now.timeIntervalSince(d) > 86_400 else { continue }
            if (try? fm.removeItem(at: f)) != nil { n += 1 }
        }
        return n
    }
}
