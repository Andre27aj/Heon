// Héon — réponses instantanées dans ⌘T : calculs, pourcentages, unités, devises, heures dans une autre ville.
// « 15% de 240 », « (12+3)*4 », « 3 km en miles », « 20 °C en F », « 120 USD en EUR », « 14h Tokyo en heure de Paris ».
import Foundation

public struct QuickAnswer: Equatable {
    public let result: String   // ce qui est copié
    public let detail: String   // rappel de la question (« 3 km = »)

    /// `rates` : taux de change (1 EUR = x devise), `now` : l'heure qu'il est.
    public static func answer(_ input: String, rates: [String: Double] = [:], now: Date = Date()) -> QuickAnswer? {
        let q = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{a0}", with: " ")
        guard !q.isEmpty, q.count < 120 else { return nil }
        return percent(q) ?? convert(q, rates: rates) ?? time(q, now: now) ?? math(q)
    }

    // MARK: nombres
    static func number(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
        if t.contains(","), t.contains(".") { t = t.replacingOccurrences(of: ",", with: "") }
        else { t = t.replacingOccurrences(of: ",", with: ".") }
        return Double(t)
    }
    public static func format(_ v: Double, max digits: Int = 6) -> String {
        if v.isNaN || v.isInfinite { return "—" }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(v) >= 1000 ? 2 : digits
        f.usesGroupingSeparator = abs(v) >= 10000
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }
    private static func groups(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    // MARK: pourcentages
    static let num = "([0-9][0-9 ]*(?:[.,][0-9]+)?)"
    static func percent(_ q: String) -> QuickAnswer? {
        if let g = groups(q, "^\(num)\\s*%\\s*(?:de|d'|of)\\s*\(num)$"), let p = number(g[1]), let b = number(g[2]) {
            return QuickAnswer(result: format(b * p / 100), detail: "\(format(p)) % de \(format(b)) =")
        }
        if let g = groups(q, "^\(num)\\s*([+-])\\s*\(num)\\s*%$"), let b = number(g[1]), let p = number(g[3]) {
            let plus = g[2] == "+"
            return QuickAnswer(result: format(plus ? b * (1 + p / 100) : b * (1 - p / 100)), detail: "\(format(b)) \(plus ? "+" : "−") \(format(p)) % =")
        }
        return nil
    }

    // MARK: unités et devises
    struct Unit { let dim: String; let factor: Double; let label: String }
    static let units: [String: Unit] = {
        var u: [String: Unit] = [:]
        func add(_ names: [String], _ dim: String, _ f: Double, _ label: String) { for n in names { u[n] = Unit(dim: dim, factor: f, label: label) } }
        add(["km", "kilometre", "kilomètre", "kilometres", "kilomètres", "kilometer", "kilometers"], "len", 1000, "km")
        add(["m", "metre", "mètre", "metres", "mètres", "meter", "meters"], "len", 1, "m")
        add(["cm", "centimetre", "centimètre", "centimetres", "centimètres"], "len", 0.01, "cm")
        add(["mm", "millimetre", "millimètre", "millimetres", "millimètres"], "len", 0.001, "mm")
        add(["mi", "mile", "miles"], "len", 1609.344, "mi")
        add(["ft", "pied", "pieds", "foot", "feet"], "len", 0.3048, "ft")
        add(["in", "pouce", "pouces", "inch", "inches"], "len", 0.0254, "in")
        add(["yd", "yard", "yards"], "len", 0.9144, "yd")
        add(["kg", "kilo", "kilos", "kilogramme", "kilogrammes", "kilogram", "kilograms"], "mass", 1, "kg")
        add(["g", "gramme", "grammes", "gram", "grams"], "mass", 0.001, "g")
        add(["lb", "lbs", "livre", "livres", "pound", "pounds"], "mass", 0.45359237, "lb")
        add(["oz", "once", "onces", "ounce", "ounces"], "mass", 0.028349523125, "oz")
        add(["t", "tonne", "tonnes"], "mass", 1000, "t")
        add(["l", "litre", "litres", "liter", "liters"], "vol", 1, "L")
        add(["ml", "millilitre", "millilitres"], "vol", 0.001, "mL")
        add(["cl", "centilitre", "centilitres"], "vol", 0.01, "cL")
        add(["gal", "gallon", "gallons"], "vol", 3.785411784, "gal")
        add(["km/h", "kmh"], "speed", 1 / 3.6, "km/h")
        add(["m/s"], "speed", 1, "m/s")
        add(["mph"], "speed", 0.44704, "mph")
        add(["noeud", "noeuds", "nœud", "nœuds", "kn", "knots"], "speed", 0.514444, "nœuds")
        add(["c", "°c", "celsius"], "temp", 0, "°C")
        add(["f", "°f", "fahrenheit"], "temp", 1, "°F")
        add(["k", "kelvin"], "temp", 2, "K")
        add(["ko", "kb"], "data", 1e3, "Ko")
        add(["mo", "mb"], "data", 1e6, "Mo")
        add(["go", "gb"], "data", 1e9, "Go")
        add(["to", "tb"], "data", 1e12, "To")
        return u
    }()
    static let currencyNames: [String: String] = [
        "€": "EUR", "euro": "EUR", "euros": "EUR", "$": "USD", "dollar": "USD", "dollars": "USD", "£": "GBP",
        "¥": "JPY", "yen": "JPY", "yens": "JPY", "dollar canadien": "CAD", "dollars canadiens": "CAD", "franc suisse": "CHF", "francs suisses": "CHF",
    ]

    static func convert(_ q: String, rates: [String: Double]) -> QuickAnswer? {
        guard let g = groups(q, "^\(num)\\s*([^0-9\\s].*?)\\s+(?:en|in|to|vers|=)\\s+(.+)$"), let v = number(g[1]) else { return nil }
        let a = g[2].lowercased().trimmingCharacters(in: .whitespaces), b = g[3].lowercased().trimmingCharacters(in: .whitespaces)
        if let ua = units[a], let ub = units[b], ua.dim == ub.dim {
            let r: Double
            if ua.dim == "temp" {
                let c = ua.factor == 0 ? v : ua.factor == 1 ? (v - 32) * 5 / 9 : v - 273.15
                r = ub.factor == 0 ? c : ub.factor == 1 ? c * 9 / 5 + 32 : c + 273.15
            } else { r = v * ua.factor / ub.factor }
            return QuickAnswer(result: "\(format(r)) \(ub.label)", detail: "\(format(v)) \(ua.label) =")
        }
        func code(_ s: String) -> String? {
            let c = currencyNames[s] ?? s.uppercased()
            return c == "EUR" || rates[c] != nil ? c : nil
        }
        if let ca = code(a), let cb = code(b) {
            let ra = ca == "EUR" ? 1 : rates[ca]!, rb = cb == "EUR" ? 1 : rates[cb]!
            let r = v / ra * rb
            let f = NumberFormatter(); f.locale = Locale(identifier: "fr_FR"); f.numberStyle = .currency; f.currencyCode = cb
            return QuickAnswer(result: f.string(from: NSNumber(value: r)) ?? format(r), detail: "\(format(v)) \(ca) =")
        }
        return nil
    }

    // MARK: heure dans une autre ville
    static let cities: [String: String] = [
        "paris": "Europe/Paris", "france": "Europe/Paris", "londres": "Europe/London", "london": "Europe/London", "lisbonne": "Europe/Lisbon",
        "lisbon": "Europe/Lisbon", "portugal": "Europe/Lisbon", "madrid": "Europe/Madrid", "berlin": "Europe/Berlin", "rome": "Europe/Rome",
        "bruxelles": "Europe/Brussels", "genève": "Europe/Zurich", "geneve": "Europe/Zurich", "zurich": "Europe/Zurich", "moscou": "Europe/Moscow",
        "istanbul": "Europe/Istanbul", "dubai": "Asia/Dubai", "dubaï": "Asia/Dubai", "tokyo": "Asia/Tokyo", "japon": "Asia/Tokyo",
        "séoul": "Asia/Seoul", "seoul": "Asia/Seoul", "pékin": "Asia/Shanghai", "pekin": "Asia/Shanghai", "shanghai": "Asia/Shanghai",
        "hong kong": "Asia/Hong_Kong", "singapour": "Asia/Singapore", "singapore": "Asia/Singapore", "bangkok": "Asia/Bangkok",
        "delhi": "Asia/Kolkata", "inde": "Asia/Kolkata", "sydney": "Australia/Sydney", "new york": "America/New_York", "nyc": "America/New_York",
        "montréal": "America/Toronto", "montreal": "America/Toronto", "toronto": "America/Toronto", "québec": "America/Toronto",
        "quebec": "America/Toronto", "chicago": "America/Chicago", "los angeles": "America/Los_Angeles",
        "san francisco": "America/Los_Angeles", "mexico": "America/Mexico_City", "são paulo": "America/Sao_Paulo", "sao paulo": "America/Sao_Paulo",
        "rio": "America/Sao_Paulo", "brésil": "America/Sao_Paulo", "buenos aires": "America/Argentina/Buenos_Aires", "dakar": "Africa/Dakar",
        "casablanca": "Africa/Casablanca", "alger": "Africa/Algiers", "tunis": "Africa/Tunis", "le caire": "Africa/Cairo",
        "johannesburg": "Africa/Johannesburg", "abidjan": "Africa/Abidjan", "réunion": "Indian/Reunion", "martinique": "America/Martinique",
        "guadeloupe": "America/Guadeloupe",
    ]
    static func city(_ s: String) -> TimeZone? {
        var c = s.lowercased().trimmingCharacters(in: .whitespaces)
        for p in ["l'heure de ", "heure de ", "heure à ", "heure a ", "time in ", "à ", "a ", "in "] where c.hasPrefix(p) { c = String(c.dropFirst(p.count)) }
        return cities[c].flatMap(TimeZone.init(identifier:))
    }
    static func time(_ q: String, now: Date) -> QuickAnswer? {
        let low = q.lowercased()
        let df = DateFormatter(); df.locale = Locale(identifier: "fr_FR"); df.dateFormat = "HH:mm"
        if let g = groups(low, "^(?:quelle )?heure (?:à|a|de) (.+?)\\s*\\??$"), let tz = city(g[1]) {
            df.timeZone = tz
            return QuickAnswer(result: df.string(from: now), detail: "Heure à \(g[1].capitalized) :")
        }
        guard let g = groups(low, "^(\\d{1,2})(?:h|:)(\\d{2})?\\s+(.+?)\\s+(?:en|in|to|vers)\\s+(.+)$"),
              let h = Int(g[1]), h < 24, let from = city(g[3]), let to = city(g[4]) else { return nil }
        let mins = Int(g[2]) ?? 0
        var cal = Calendar(identifier: .gregorian); cal.timeZone = from
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = h; comps.minute = mins
        guard let d = cal.date(from: comps) else { return nil }
        df.timeZone = to
        var out = df.string(from: d)
        var calTo = Calendar(identifier: .gregorian); calTo.timeZone = to
        let dTo = calTo.dateComponents([.year, .month, .day], from: d), dFrom = cal.dateComponents([.year, .month, .day], from: d)
        if dTo != dFrom, let a = calTo.date(from: dTo), let b = cal.date(from: dFrom) { out += a > b ? " (le lendemain)" : " (la veille)" }
        return QuickAnswer(result: out, detail: "\(String(format: "%02d:%02d", h, mins)) à \(g[3].capitalized) =")
    }

    // MARK: calculs (+ − × ÷ ^ parenthèses ; « x » et « : » acceptés)
    static func math(_ q: String) -> QuickAnswer? {
        var s = q.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")
        s = s.replacingOccurrences(of: "=", with: "").trimmingCharacters(in: .whitespaces)
        // au moins un opérateur entre deux nombres (sinon « 2024 » ou « iphone 15 » deviendraient des calculs)
        guard s.range(of: "^[0-9 .,+\\-*/x:^()%]+$", options: .regularExpression) != nil,
              s.range(of: "[0-9)]\\s*[+\\-*/x:^]\\s*[0-9(]", options: .regularExpression) != nil else { return nil }
        s = s.replacingOccurrences(of: "x", with: "*").replacingOccurrences(of: ":", with: "/")
        var p = Parser(Array(s.replacingOccurrences(of: " ", with: "")))
        guard let v = p.expr(), p.done, v.isFinite else { return nil }
        return QuickAnswer(result: format(v, max: 8), detail: q.trimmingCharacters(in: .whitespaces) + " =")
    }
    struct Parser {
        var c: [Character]; var i = 0
        init(_ c: [Character]) { self.c = c }
        var done: Bool { i == c.count }
        mutating func expr() -> Double? {
            guard var v = term() else { return nil }
            while i < c.count, c[i] == "+" || c[i] == "-" { let op = c[i]; i += 1; guard let r = term() else { return nil }; v = op == "+" ? v + r : v - r }
            return v
        }
        mutating func term() -> Double? {
            guard var v = power() else { return nil }
            while i < c.count, c[i] == "*" || c[i] == "/" { let op = c[i]; i += 1; guard let r = power() else { return nil }; v = op == "*" ? v * r : v / r }
            return v
        }
        mutating func power() -> Double? {
            guard let b = unary() else { return nil }
            if i < c.count, c[i] == "^" { i += 1; guard let e = power() else { return nil }; return pow(b, e) }
            return b
        }
        mutating func unary() -> Double? {
            if i < c.count, c[i] == "-" { i += 1; return unary().map { -$0 } }
            if i < c.count, c[i] == "+" { i += 1; return unary() }
            return atom()
        }
        mutating func atom() -> Double? {
            if i < c.count, c[i] == "(" {
                i += 1
                let v = expr()
                guard i < c.count, c[i] == ")" else { return nil }
                i += 1
                return v.map { postfix($0) }
            }
            let start = i
            while i < c.count, c[i].isNumber || c[i] == "." || c[i] == "," { i += 1 }
            guard i > start, let v = QuickAnswer.number(String(c[start..<i])) else { return nil }
            return postfix(v)
        }
        mutating func postfix(_ v: Double) -> Double {
            if i < c.count, c[i] == "%" { i += 1; return v / 100 }
            return v
        }
    }
}
