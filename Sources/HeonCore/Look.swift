// Héon — couleurs et apparence des espaces.
import Foundation

public struct RGB: Equatable { public var r: Double; public var g: Double; public var b: Double }

public enum Colors {
    public static func rgb(_ hex: String) -> RGB {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let n = s.count == 6 ? UInt32(s, radix: 16) ?? 0xB9A9F0 : 0xB9A9F0
        return RGB(r: Double((n >> 16) & 255), g: Double((n >> 8) & 255), b: Double(n & 255))
    }
    public static func isDark(_ hex: String) -> Bool {
        let c = rgb(hex)
        return (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 255 < 0.55
    }
    public static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func c(_ v: Double) -> String {
            var n = v.isFinite ? v : 0
            if n <= 1.0001 { n *= 255 }
            return String(format: "%02X", Int(max(0, min(255, n.rounded()))))
        }
        return "#" + c(r) + c(g) + c(b)
    }
    static func validHex(_ s: String) -> String {
        s.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil ? s.uppercased() : ""
    }
}

public let backgroundFileRE = "^[a-f0-9]{16}\\.(png|jpe?g|gif|webp|avif|heic|mp4|webm|mov|m4v)$"

extension Look {
    /// Toujours repassée par ici : valeurs bornées, nom de fichier vérifié.
    public static func sanitize(_ l: Look) -> Look {
        var o = Look()
        o.grad = Colors.validHex(l.grad)
        o.anim = l.anim && !o.grad.isEmpty
        o.tint = l.tint.isFinite ? min(1, max(0.3, l.tint)) : 0.74
        o.theme = ["light", "dark", "system"].contains(l.theme) ? l.theme : "auto"
        o.grain = l.grain.isFinite ? min(1, max(0, l.grain)) : 0
        o.nightColor = Colors.validHex(l.nightColor)
        o.nightGrad = o.nightColor.isEmpty ? "" : Colors.validHex(l.nightGrad)
        if let bg = l.bg, bg.file.range(of: backgroundFileRE, options: .regularExpression) != nil {
            o.bg = Background(file: bg.file, kind: bg.kind == "video" ? "video" : "image",
                              blur: bg.blur.isFinite ? min(40, max(0, bg.blur)) : 0,
                              dim: bg.dim.isFinite ? min(0.8, max(0, bg.dim)) : 0.15)
        }
        return o
    }

    /// Texte clair sur fond sombre ? `systemDark` : apparence actuelle de macOS (pour le thème « system »).
    public func isDark(color: String, systemDark: Bool) -> Bool {
        switch theme {
        case "light": return false
        case "dark": return true
        case "system": return systemDark
        default:
            if let bg { return bg.dim >= 0.35 || Colors.isDark(color) }
            return Colors.isDark(color) && (grad.isEmpty || Colors.isDark(grad))
        }
    }
}
