// Héon — remplissage automatique des adresses et des cartes bancaires (autofill.json).
// Le numéro de carte est chiffré comme les mots de passe (SafeStorage, clé du trousseau) ; il n'arrive dans
// une page qu'après un clic sur la carte ET Touch ID (ou le mot de passe du Mac), et seulement en HTTPS.
// Le cryptogramme (CVC) n'est jamais enregistré. Rien n'est proposé ni enregistré en navigation privée.
import AppKit
import SwiftUI
import HeonCore

struct AddressCard: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var given = "", family = "", org = "", email = "", tel = ""
    var street = "", street2 = "", postal = "", city = "", region = "", country = ""
    var used: Double = 0
    var fullName: String { [given, family].filter { !$0.isEmpty }.joined(separator: " ") }
    var summary: String { [street, [postal, city].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: ", ") }
}

struct CardEntry: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var holder = ""
    var number = ""        // base64 du numéro chiffré
    var last4 = ""
    var brand = ""
    var expMonth = 0, expYear = 0
    var used: Double = 0
    var label: String { "\(brand.isEmpty ? T("Carte") : brand) •••• \(last4)" }
    var expiry: String { expMonth > 0 ? String(format: "%02d/%02d", expMonth, expYear % 100) : "" }
}

final class Autofill {
    static let shared = Autofill()
    private(set) var addresses: [AddressCard] = []
    private(set) var cards: [CardEntry] = []
    private struct DB: Codable { var addresses: [AddressCard]; var cards: [CardEntry] }
    private init() {
        if let db = JSONFile.read(DB.self, "autofill.json") { addresses = db.addresses; cards = db.cards }
    }
    private func save() { JSONFile.write(DB(addresses: addresses, cards: cards), "autofill.json") }

    // ---------- cartes ----------
    static func digits(_ s: String) -> String { s.filter(\.isNumber) }
    static func luhn(_ n: String) -> Bool {
        let d = n.compactMap(\.wholeNumberValue)
        guard (12...19).contains(d.count) else { return false }
        var sum = 0
        for (i, x) in d.reversed().enumerated() { let y = i % 2 == 1 ? x * 2 : x; sum += y > 9 ? y - 9 : y }
        return sum % 10 == 0
    }
    static func brand(_ n: String) -> String {
        if n.hasPrefix("4") { return "Visa" }
        if let p2 = Int(n.prefix(2)), (51...55).contains(p2) { return "Mastercard" }
        if let p4 = Int(n.prefix(4)), (2221...2720).contains(p4) { return "Mastercard" }
        if n.hasPrefix("34") || n.hasPrefix("37") { return "American Express" }
        if n.hasPrefix("6011") || n.hasPrefix("65") { return "Discover" }
        return ""
    }
    func number(of c: CardEntry) -> String? { Data(base64Encoded: c.number).flatMap { SafeStorage.shared.decrypt($0) } }

    @discardableResult
    func upsertCard(holder: String, number: String, month: Int, year: Int, id: String? = nil) -> Bool {
        let n = Self.digits(number)
        guard Self.luhn(n), let enc = SafeStorage.shared.encrypt(n)?.base64EncodedString() else { return false }
        let y = year < 100 && year > 0 ? 2000 + year : year
        if let i = cards.firstIndex(where: { $0.id == id || ($0.last4 == String(n.suffix(4)) && self.number(of: $0) == n) }) {
            cards[i].holder = holder; cards[i].number = enc; cards[i].last4 = String(n.suffix(4)); cards[i].brand = Self.brand(n)
            cards[i].expMonth = month; cards[i].expYear = y
        } else {
            cards.append(CardEntry(holder: holder, number: enc, last4: String(n.suffix(4)), brand: Self.brand(n), expMonth: month, expYear: y))
        }
        save()
        return true
    }
    func deleteCard(_ id: String) { cards.removeAll { $0.id == id }; save() }

    // ---------- adresses ----------
    func upsertAddress(_ a: AddressCard) {
        if let i = addresses.firstIndex(where: { $0.id == a.id }) { addresses[i] = a } else { addresses.append(a) }
        save()
    }
    func deleteAddress(_ id: String) { addresses.removeAll { $0.id == id }; save() }

    /// Code pays (FR, BE…) à partir du nom saisi (« France », « Belgique », « Germany »…).
    static func countryCode(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.count == 2 { return n.uppercased() }
        for code in Locale.Region.isoRegions.map(\.identifier) where code.count == 2 {
            for loc in [Locale(identifier: "fr_FR"), Locale(identifier: "en_US")] {
                if loc.localizedString(forRegionCode: code)?.compare(n, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return code }
            }
        }
        return ""
    }

    // ---------- pont avec les pages ----------
    func query(kind: String, secure: Bool) -> [[String: String]] {
        if kind == "card" {
            guard secure else { return [] }
            return cards.sorted { $0.used > $1.used }.map { ["id": $0.id, "title": $0.label, "sub": [$0.holder, $0.expiry].filter { !$0.isEmpty }.joined(separator: " · ")] }
        }
        return addresses.sorted { $0.used > $1.used }.map { ["id": $0.id, "title": $0.fullName.nilIfEmpty ?? $0.email.nilIfEmpty ?? T("Adresse"), "sub": $0.summary] }
    }
    func fill(kind: String, id: String, secure: Bool, host: String, done: @escaping (Any?) -> Void) {
        if kind == "card" {
            guard secure, let i = cards.firstIndex(where: { $0.id == id }) else { return done(nil) }
            Passwords.shared.unlock(T("remplir la carte {0} sur {1}", cards[i].label, host)) { ok in
                guard ok, let n = self.number(of: self.cards[i]) else { return done(nil) }
                self.cards[i].used = nowMs(); self.save()
                let c = self.cards[i]
                done(["ccName": c.holder, "ccNumber": n, "ccExpMonth": c.expMonth, "ccExpYear": c.expYear])
            }
            return
        }
        guard let i = addresses.firstIndex(where: { $0.id == id }) else { return done(nil) }
        addresses[i].used = nowMs(); save()
        let a = addresses[i]
        done(["given": a.given, "family": a.family, "name": a.fullName, "org": a.org, "email": a.email, "tel": a.tel,
              "street": a.street, "street2": a.street2, "postal": a.postal, "city": a.city, "region": a.region,
              "country": a.country, "countryCode": Self.countryCode(a.country)])
    }

    /// Formulaire envoyé avec une carte ou une adresse nouvelle : on propose de l'enregistrer.
    func captured(_ d: [String: Any], secure: Bool, window: NSWindow?) {
        let s = { (k: String) in (d[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        if s("kind") == "card" {
            let n = Self.digits(s("ccNumber"))
            guard secure, Self.luhn(n), !cards.contains(where: { number(of: $0) == n }) else { return }
            let m = Int(s("ccExpMonth")) ?? 0, y = Int(s("ccExpYear")) ?? 0
            ask(T("Enregistrer la carte {0} •••• {1} dans Héon ?", Self.brand(n).nilIfEmpty ?? T("Carte"), String(n.suffix(4))),
                T("Le numéro est chiffré sur ce Mac ; Touch ID sera demandé à chaque remplissage. Le cryptogramme n’est jamais enregistré."), window) {
                self.upsertCard(holder: s("ccName"), number: n, month: m, year: y)
            }
            return
        }
        var a = AddressCard()
        a.given = s("given"); a.family = s("family"); a.org = s("org"); a.email = s("email"); a.tel = s("tel")
        a.street = s("street"); a.street2 = s("street2"); a.postal = s("postal"); a.city = s("city"); a.region = s("region"); a.country = s("country")
        if a.given.isEmpty && a.family.isEmpty, !s("name").isEmpty {
            let parts = s("name").split(separator: " ", maxSplits: 1).map(String.init)
            a.given = parts.first ?? ""; a.family = parts.count > 1 ? parts[1] : ""
        }
        guard !a.street.isEmpty, !(a.postal.isEmpty && a.city.isEmpty) else { return }
        let key = { (x: AddressCard) in (x.street + "|" + x.postal).lowercased().filter { !$0.isWhitespace } }
        guard !addresses.contains(where: { key($0) == key(a) }) else { return }
        ask(T("Enregistrer cette adresse dans Héon ?"), [a.fullName, a.summary].filter { !$0.isEmpty }.joined(separator: "\n"), window) {
            self.upsertAddress(a)
        }
    }
    private var asking = false
    private func ask(_ title: String, _ info: String, _ window: NSWindow?, _ yes: @escaping () -> Void) {
        if ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil { yes(); return }
        guard !asking else { return }
        asking = true
        let al = NSAlert()
        al.messageText = title
        al.informativeText = info
        al.addButton(withTitle: T("Enregistrer"))
        al.addButton(withTitle: T("Pas maintenant"))
        let done = { (r: NSApplication.ModalResponse) in self.asking = false; if r == .alertFirstButtonReturn { yes() } }
        if let window { al.beginSheetModal(for: window, completionHandler: done) } else { done(al.runModal()) }
    }
}

// MARK: - Réglages › Remplissage automatique
struct AutofillView: View {
    @State private var tick = 0
    @State private var editingAddress: AddressCard?
    @State private var editingCard: CardForm?
    struct CardForm: Identifiable { var id: String?; var holder = "", number = "", month = "", year = "" ; var formId: String { id ?? "new" } }

    var body: some View {
        let af = Autofill.shared
        let _ = tick
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Section(title: T("Adresses"), icon: "house") {
                    Text(T("Proposées dans les formulaires (livraison, inscription…). Héon propose aussi d’enregistrer une adresse tapée dans un formulaire.")).font(.caption).foregroundStyle(.secondary)
                    ForEach(af.addresses) { a in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(a.fullName.nilIfEmpty ?? a.email.nilIfEmpty ?? T("Adresse")).font(.headline)
                                Text([a.summary, a.country].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary).font(.caption)
                            }
                            Spacer()
                            Button(T("Modifier")) { editingAddress = a }
                            Button { af.deleteAddress(a.id); tick += 1 } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    Button(T("Ajouter une adresse…")) { editingAddress = AddressCard() }
                }
                Section(title: T("Cartes bancaires"), icon: "creditcard") {
                    Text(T("Numéro chiffré sur ce Mac ; Touch ID demandé à chaque remplissage, seulement sur les sites en HTTPS. Le cryptogramme n’est jamais enregistré.")).font(.caption).foregroundStyle(.secondary)
                    ForEach(af.cards) { c in
                        HStack {
                            Image(systemName: "creditcard")
                            VStack(alignment: .leading) {
                                Text(c.label).font(.headline)
                                Text([c.holder, c.expiry].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary).font(.caption)
                            }
                            Spacer()
                            Button(T("Modifier")) {
                                editingCard = CardForm(id: c.id, holder: c.holder, number: "", month: c.expMonth > 0 ? String(c.expMonth) : "", year: c.expYear > 0 ? String(c.expYear) : "")
                            }
                            Button { af.deleteCard(c.id); tick += 1 } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    Button(T("Ajouter une carte…")) { editingCard = CardForm(id: nil) }
                }
            }.padding(16)
        }
        .sheet(item: $editingAddress) { a in AddressEditor(address: a) { tick += 1 } }
        .sheet(item: Binding(get: { editingCard.map { IdentifiedCard(form: $0) } }, set: { editingCard = $0?.form })) { c in
            CardEditor(form: c.form) { tick += 1 }
        }
    }
    struct IdentifiedCard: Identifiable { var form: CardForm; var id: String { form.formId } }
}

struct AddressEditor: View {
    @Environment(\.dismiss) var dismiss
    @State var address: AddressCard
    var onSave: () -> Void
    var body: some View {
        Form {
            TextField(T("Prénom"), text: $address.given)
            TextField(T("Nom de famille"), text: $address.family)
            TextField(T("Société"), text: $address.org)
            TextField(T("E-mail"), text: $address.email)
            TextField(T("Téléphone"), text: $address.tel)
            TextField(T("Adresse"), text: $address.street)
            TextField(T("Complément d’adresse"), text: $address.street2)
            TextField(T("Code postal"), text: $address.postal)
            TextField(T("Ville"), text: $address.city)
            TextField(T("Région / département"), text: $address.region)
            TextField(T("Pays"), text: $address.country)
            HStack {
                Spacer()
                Button(T("Annuler")) { dismiss() }
                Button(T("Enregistrer")) { Autofill.shared.upsertAddress(address); onSave(); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 420)
    }
}

struct CardEditor: View {
    @Environment(\.dismiss) var dismiss
    @State var form: AutofillView.CardForm
    var onSave: () -> Void
    @State private var error = ""
    var body: some View {
        Form {
            TextField(T("Titulaire"), text: $form.holder)
            SecureField(form.id == nil ? T("Numéro de carte") : T("Numéro de carte (retaper pour modifier)"), text: $form.number)
            HStack {
                TextField(T("Mois (MM)"), text: $form.month)
                TextField(T("Année (AAAA)"), text: $form.year)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(T("Annuler")) { dismiss() }
                Button(T("Enregistrer")) { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 380)
    }
    func save() {
        let m = Int(form.month) ?? 0, y = Int(form.year) ?? 0
        guard (0...12).contains(m) else { error = T("Mois invalide"); return }
        let af = Autofill.shared
        if form.number.isEmpty, let id = form.id, let c = af.cards.first(where: { $0.id == id }) {
            // numéro inchangé : déchiffré seulement après Touch ID
            Passwords.shared.unlock(T("modifier la carte {0}", c.label)) { ok in
                guard ok, let n = af.number(of: c) else { return }
                af.upsertCard(holder: form.holder, number: n, month: m, year: y, id: id)
                onSave(); dismiss()
            }
            return
        }
        guard af.upsertCard(holder: form.holder, number: form.number, month: m, year: y, id: form.id) else { error = T("Numéro de carte invalide"); return }
        onSave(); dismiss()
    }
}
