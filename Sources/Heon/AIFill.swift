// Héon — « Remplir le formulaire avec l'IA » : on colle un texte (mail, PDF copié, fiche…), l'IA associe ses
// informations aux champs de la page, et Héon les remplit. Jamais les mots de passe ni les cartes, jamais d'envoi :
// tu vérifies et tu envoies toi-même.
import AppKit
import WebKit
import HeonCore

enum AIFill {
    /// Champs visibles du formulaire (dans le monde isolé de Héon ; gardés pour le remplissage).
    static let collectJS = """
    (() => {
      const bad = /(cc-|card|cvc|cvv|iban|password|passwd|mot.?de.?passe|otp|one-time)/i;
      const els = [...document.querySelectorAll('input, select, textarea')].filter((e) => {
        const t = (e.type || '').toLowerCase();
        if (['hidden', 'password', 'submit', 'button', 'reset', 'image', 'file', 'search'].includes(t)) return false;
        if (e.disabled || e.readOnly) return false;
        if (bad.test([e.autocomplete, e.name, e.id].join(' '))) return false;
        const r = e.getBoundingClientRect(), s = getComputedStyle(e);
        return r.width > 0 && r.height > 0 && s.visibility !== 'hidden';
      }).slice(0, 80);
      window.__heonAIFields = els;
      const label = (e) => {
        const l = (e.labels && e.labels[0]) || e.closest('label');
        let t = (l && l.innerText) || e.getAttribute('aria-label') || '';
        if (!t && e.getAttribute('aria-labelledby')) { const x = document.getElementById(e.getAttribute('aria-labelledby')); t = x ? x.innerText : ''; }
        if (!t) { let p = e.previousElementSibling; while (p && !t) { t = (p.innerText || '').trim(); p = p.previousElementSibling; } }
        return t.trim().replace(/\\s+/g, ' ').slice(0, 80);
      };
      return els.map((e, i) => {
        const o = { i, kind: e.tagName === 'SELECT' ? 'select' : e.tagName === 'TEXTAREA' ? 'textarea' : (e.type || 'text'),
          name: e.name || e.id || '', label: label(e), placeholder: e.placeholder || '', autocomplete: e.autocomplete || '' };
        if (e.tagName === 'SELECT') o.options = [...e.options].map((x) => x.text.trim()).filter(Boolean).slice(0, 60);
        if (e.type === 'radio' || e.type === 'checkbox') o.option = label(e) || e.value;
        if (e.value && e.type !== 'radio' && e.type !== 'checkbox') o.current = String(e.value).slice(0, 60);
        return o;
      });
    })()
    """

    static func fillJS(_ values: [String: String]) -> String {
        let j = (try? JSONSerialization.data(withJSONObject: values)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        (() => {
          const V = \(j), els = window.__heonAIFields || []; let n = 0;
          const set = (e, v) => {
            const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : e.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
            const d = Object.getOwnPropertyDescriptor(proto, 'value'); d && d.set ? d.set.call(e, v) : (e.value = v);
          };
          for (const [k, v] of Object.entries(V)) {
            const e = els[+k]; if (!e || v === null || v === undefined || v === '') continue;
            const val = String(v);
            if (e.type === 'checkbox' || e.type === 'radio') {
              const on = /^(true|oui|yes|1|x|checked)$/i.test(val) || (e.type === 'radio');
              if (!on) continue; e.checked = true;
            } else if (e.tagName === 'SELECT') {
              const o = [...e.options].find((x) => x.text.trim().toLowerCase() === val.toLowerCase() || x.value.toLowerCase() === val.toLowerCase())
                || [...e.options].find((x) => x.text.toLowerCase().includes(val.toLowerCase()));
              if (!o) continue; set(e, o.value);
            } else set(e, val);
            e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true }));
            const old = e.style.boxShadow; e.style.boxShadow = '0 0 0 3px rgba(139,124,246,.55)'; setTimeout(() => (e.style.boxShadow = old), 2500);
            n++;
          }
          return n;
        })()
        """
    }

    /// Demande le texte, puis remplit le formulaire de l'onglet actif.
    static func run(in c: BrowserWindowController) {
        guard let v = c.activeWebView, let w = c.window else { return }
        guard AI.shared.available else {
            c.model.show(T("Active une IA dans Réglages › IA pour remplir les formulaires"), seconds: 3); return
        }
        v.evaluateJavaScript(collectJS, in: nil, in: WebEngine.shared.world) { r in
            let fields = (try? r.get()) as? [[String: Any]] ?? []
            guard !fields.isEmpty else { c.model.show(T("Aucun champ à remplir sur cette page"), seconds: 2.4); return }
            let a = NSAlert()
            a.messageText = T("Remplir le formulaire avec l’IA")
            a.informativeText = T("Colle le texte qui contient les informations (mail, document, fiche…). L’IA remplit les {0} champs qu’elle peut ; rien n’est envoyé, tu vérifies avant. Jamais les mots de passe ni les cartes.", fields.count)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
            let tv = NSTextView(frame: scroll.bounds)
            tv.isRichText = false; tv.font = .systemFont(ofSize: 12.5); tv.autoresizingMask = [.width]
            tv.string = NSPasteboard.general.string(forType: .string).map { String($0.prefix(8000)) } ?? ""
            scroll.documentView = tv; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
            a.accessoryView = scroll
            a.addButton(withTitle: T("Remplir")); a.addButton(withTitle: T("Annuler"))
            a.window.initialFirstResponder = tv
            a.beginSheetModal(for: w) { resp in
                let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard resp == .alertFirstButtonReturn, !text.isEmpty else { return }
                c.model.show(T("L’IA remplit le formulaire…"), seconds: 30)
                Task { @MainActor in
                    do {
                        let values = try await ask(fields: fields, text: text, page: v.title ?? "")
                        let n = (try? await v.evaluateJavaScript(fillJS(values), in: nil, contentWorld: WebEngine.shared.world)) as? Int ?? 0
                        c.model.show(n == 0 ? T("L’IA n’a rien trouvé à remplir") : T("{0} champs remplis : vérifie avant d’envoyer", n), seconds: 4)
                    } catch { c.model.show("⚠️ " + error.localizedDescription, seconds: 4) }
                }
            }
        }
    }

    /// L'IA répond { "index": "valeur" } pour les champs qu'elle peut remplir à partir du texte.
    static func ask(fields: [[String: Any]], text: String, page: String) async throws -> [String: String] {
        let fj = (try? JSONSerialization.data(withJSONObject: fields)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let system = """
        You fill web forms from the user's text. You receive the form fields (index, kind, label, name, placeholder, options) and a text.
        Reply with JSON only: {"fields": {"<index>": "<value>"}}. Include only fields whose value is clearly given by the text; never invent.
        For selects, use one of the option texts exactly. For checkboxes/radios use "true" to check. Dates: YYYY-MM-DD for kind=date.
        Keep the language and spelling of the text. Never fill passwords, card numbers or one-time codes.
        """
        let a = try await AI.shared.complete(system: system, user: "Page: \(page)\n\nFields:\n\(fj)\n\n<text>\n\(text)\n</text>")
        guard let s = a.firstIndex(of: "{"), let e = a.lastIndex(of: "}"), s < e,
              let j = (try? JSONSerialization.jsonObject(with: Data(a[s...e].utf8))) as? [String: Any] else { throw AI.AIError.empty }
        let raw = (j["fields"] as? [String: Any]) ?? j
        var out: [String: String] = [:]
        for (k, v) in raw where Int(k) != nil { out[k] = (v as? String) ?? (v as? NSNumber)?.stringValue ?? (v as? Bool).map { $0 ? "true" : "" } }
        return out.compactMapValues { $0.isEmpty ? nil : $0 }
    }
}
