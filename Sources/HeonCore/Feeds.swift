// Héon — dossiers vivants (flux RSS / Atom, chaîne YouTube, pull requests GitHub) et agenda ICS.
import Foundation

public struct FeedItem: Equatable, Hashable {
    public var title: String
    public var url: String
    public var date: Date?
    public init(title: String, url: String, date: Date? = nil) { self.title = title; self.url = url; self.date = date }
}

public enum Feeds {
    /// RSS 2.0 et Atom (YouTube publie en Atom).
    public static func parse(_ data: Data) -> (title: String, items: [FeedItem]) {
        let p = FeedParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.shouldResolveExternalEntities = false
        x.parse()
        return (p.feedTitle, p.items)
    }

    final class FeedParser: NSObject, XMLParserDelegate {
        var items: [FeedItem] = []
        var feedTitle = ""
        var inItem = false
        var text = ""
        var cur = FeedItem(title: "", url: "")
        func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            text = ""
            let name = el.lowercased()
            if name == "item" || name == "entry" { inItem = true; cur = FeedItem(title: "", url: "") }
            if inItem, name == "link", let href = a["href"], a["rel"] == nil || a["rel"] == "alternate" { cur.url = href }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, foundCDATA d: Data) { text += String(data: d, encoding: .utf8) ?? "" }
        func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
            let name = el.lowercased()
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if inItem {
                switch name {
                case "title": cur.title = t
                case "link": if cur.url.isEmpty { cur.url = t }
                case "pubdate", "published", "updated", "dc:date": if cur.date == nil { cur.date = Feeds.date(t) }
                case "item", "entry":
                    inItem = false
                    if !cur.url.isEmpty { items.append(cur) }
                default: break
                }
            } else if name == "title", feedTitle.isEmpty { feedTitle = t }
            text = ""
        }
    }

    static func date(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// Réponse de l'API GitHub (recherche d'issues ou liste de pull requests) → éléments.
    public static func parseGitHub(_ data: Data) -> [FeedItem] {
        guard let j = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let arr: [[String: Any]] = (j as? [[String: Any]]) ?? ((j as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        return arr.compactMap { pr in
            guard let url = pr["html_url"] as? String, let title = pr["title"] as? String else { return nil }
            var repo = ""
            if let r = pr["repository_url"] as? String { repo = r.components(separatedBy: "/repos/").last ?? "" }
            else if let b = pr["base"] as? [String: Any], let r = b["repo"] as? [String: Any] { repo = r["full_name"] as? String ?? "" }
            let n = pr["number"] as? Int
            let label = repo.isEmpty ? title : "\(title) · \(repo.split(separator: "/").last ?? "")#\(n ?? 0)"
            return FeedItem(title: label, url: url, date: (pr["updated_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
        }
    }
}

// ---------- agenda ICS ----------
public struct CalendarEvent: Equatable, Hashable {
    public var title: String
    public var start: Date
    public var end: Date
    public var location: String
    public var joinURL: String?
    public var allDay: Bool
}

public enum ICS {
    static let meetingRE = try! NSRegularExpression(
        pattern: "https://(meet\\.google\\.com/[a-z0-9-]+|[\\w.-]*zoom\\.us/(j|my|w)/[\\w?=&.-]+|teams\\.microsoft\\.com/l/meetup-join/[^\\s\"<>]+|teams\\.live\\.com/meet/[^\\s\"<>]+|[\\w.-]*webex\\.com/[^\\s\"<>]+|whereby\\.com/[\\w-]+|facetime\\.apple\\.com/join[^\\s\"<>]+|discord\\.gg/[\\w-]+)",
        options: .caseInsensitive)

    public static func joinLink(in text: String) -> String? {
        let r = NSRange(text.startIndex..., in: text)
        guard let m = meetingRE.firstMatch(in: text, range: r), let rr = Range(m.range, in: text) else { return nil }
        return String(text[rr])
    }

    struct Prop { var name: String; var params: [String: String]; var value: String }

    static func unfold(_ s: String) -> [String] {
        var out: [String] = []
        for line in s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !out.isEmpty { out[out.count - 1] += line.dropFirst() } else { out.append(line) }
        }
        return out
    }

    static func prop(_ line: String) -> Prop? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let head = line[..<colon]
        let parts = head.split(separator: ";").map(String.init)
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { params[kv[0].uppercased()] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        let value = String(line[line.index(after: colon)...])
            .replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
        return Prop(name: parts[0].uppercased(), params: params, value: value)
    }

    static func date(_ p: Prop) -> (Date, Bool)? {
        let v = p.value.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        if p.params["VALUE"] == "DATE" || v.count == 8 {
            f.dateFormat = "yyyyMMdd"
            f.timeZone = .current
            return f.date(from: String(v.prefix(8))).map { ($0, true) }
        }
        if v.hasSuffix("Z") {
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        } else {
            f.timeZone = p.params["TZID"].flatMap { TimeZone(identifier: $0) } ?? .current
            f.dateFormat = "yyyyMMdd'T'HHmmss"
        }
        return f.date(from: v).map { ($0, false) }
    }

    /// Événements entre `from` et `to` (récurrences simples comprises : RRULE DAILY / WEEKLY / MONTHLY / YEARLY).
    public static func events(_ text: String, from: Date, to: Date) -> [CalendarEvent] {
        var out: [CalendarEvent] = []
        var props: [Prop]? = nil
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let dayCodes = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        for line in unfold(text) {
            if line == "BEGIN:VEVENT" { props = []; continue }
            if line == "END:VEVENT", let ps = props {
                props = nil
                guard let sp = ps.first(where: { $0.name == "DTSTART" }), let (start, allDay) = date(sp) else { continue }
                if ps.first(where: { $0.name == "STATUS" })?.value.uppercased() == "CANCELLED" { continue }
                let end = ps.first(where: { $0.name == "DTEND" }).flatMap(date)?.0 ?? start.addingTimeInterval(allDay ? 86400 : 3600)
                let dur = end.timeIntervalSince(start)
                let title = ps.first(where: { $0.name == "SUMMARY" })?.value ?? T("(sans titre)")
                let loc = ps.first(where: { $0.name == "LOCATION" })?.value ?? ""
                let blob = ps.filter { ["LOCATION", "DESCRIPTION", "URL", "X-GOOGLE-CONFERENCE"].contains($0.name) }.map(\.value).joined(separator: "\n")
                let join = joinLink(in: blob)
                let ex = Set(ps.filter { $0.name == "EXDATE" }.flatMap { p in
                    p.value.split(separator: ",").compactMap { date(Prop(name: "EXDATE", params: p.params, value: String($0)))?.0 }
                })
                func add(_ s: Date) {
                    if ex.contains(s) { return }
                    let e = s.addingTimeInterval(dur)
                    if e > from && s < to { out.append(CalendarEvent(title: title, start: s, end: e, location: loc, joinURL: join, allDay: allDay)) }
                }
                guard let rr = ps.first(where: { $0.name == "RRULE" })?.value else { add(start); continue }
                var rule: [String: String] = [:]
                for kv in rr.split(separator: ";") { let a = kv.split(separator: "=", maxSplits: 1).map(String.init); if a.count == 2 { rule[a[0]] = a[1] } }
                let interval = max(1, Int(rule["INTERVAL"] ?? "1") ?? 1)
                let count = Int(rule["COUNT"] ?? "") ?? Int.max
                let until = rule["UNTIL"].flatMap { date(Prop(name: "UNTIL", params: [:], value: $0))?.0 } ?? .distantFuture
                let byDay = (rule["BYDAY"] ?? "").split(separator: ",").compactMap { d -> Int? in dayCodes[String(d.suffix(2))] }
                var n = 0
                var cursor = start
                var guardIter = 0
                while cursor <= until && cursor < to && n < count && guardIter < 5000 {
                    guardIter += 1
                    switch rule["FREQ"] {
                    case "WEEKLY" where !byDay.isEmpty:
                        // toutes les occurrences de la semaine de `cursor`
                        let weekStart = cal.date(byAdding: .day, value: -(cal.component(.weekday, from: cursor) - 1), to: cursor)!
                        for wd in byDay.sorted() {
                            let d = cal.date(byAdding: .day, value: wd - 1, to: weekStart)!
                            if d < start || d > until || n >= count { continue }
                            n += 1; add(d)
                        }
                        cursor = cal.date(byAdding: .weekOfYear, value: interval, to: cursor)!
                    case "DAILY": n += 1; add(cursor); cursor = cal.date(byAdding: .day, value: interval, to: cursor)!
                    case "WEEKLY": n += 1; add(cursor); cursor = cal.date(byAdding: .weekOfYear, value: interval, to: cursor)!
                    case "MONTHLY": n += 1; add(cursor); cursor = cal.date(byAdding: .month, value: interval, to: cursor)!
                    case "YEARLY": n += 1; add(cursor); cursor = cal.date(byAdding: .year, value: interval, to: cursor)!
                    default: add(cursor); n = count
                    }
                }
                continue
            }
            if props != nil, let p = prop(line) { props!.append(p) }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Prochaine réunion à afficher : en cours, ou qui commence dans les 12 prochaines heures (hors journées entières).
    public static func next(_ text: String, now: Date = Date()) -> CalendarEvent? {
        events(text, from: now, to: now.addingTimeInterval(12 * 3600)).first { !$0.allDay }
    }
}
