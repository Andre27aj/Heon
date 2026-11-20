// Héon — notifications des sites (Gmail, Messenger, agendas…).
// WebKit n'ouvre pas ses notifications aux navigateurs tiers : la page reçoit une API « Notification » de Héon
// (monde de la page), qui passe par le pont et s'affiche en notification macOS. Autorisation demandée site par site,
// seulement après un geste de l'utilisateur ; jamais en navigation privée ni en http.
// Limite : pas de « push » quand la page est fermée (service workers) — un onglet épinglé autorisé reste ouvert pour ça.
import AppKit
import WebKit
import UserNotifications
import HeonCore

final class SiteNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SiteNotifications()
    private var authorized: Bool?

    /// Script injecté dans le monde de la page (avant les scripts du site). `granted` / `denied` : origines déjà décidées.
    static func shim(granted: [String], denied: [String]) -> String {
        let g = (try? JSONSerialization.data(withJSONObject: granted)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let d = (try? JSONSerialization.data(withJSONObject: denied)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        (() => {
          if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.heonPage) return;
          const h = window.webkit.messageHandlers.heonPage;
          const post = (ch, args) => h.postMessage({ ch, args: args || [] });
          const G = \(g), D = \(d);
          let perm = G.includes(location.origin) ? 'granted' : D.includes(location.origin) ? 'denied' : 'default';
          if (location.protocol !== 'https:' && !/^(localhost|127\\.0\\.0\\.1)$/.test(location.hostname)) perm = 'denied';
          const live = new Map();
          class HeonNotification extends EventTarget {
            constructor(title, opts) {
              super();
              opts = opts || {};
              this.title = String(title); this.body = String(opts.body || ''); this.tag = String(opts.tag || '');
              this.icon = opts.icon ? String(opts.icon) : ''; this.data = opts.data === undefined ? null : opts.data;
              this.silent = !!opts.silent; this.onclick = this.onshow = this.onclose = this.onerror = null;
              const id = Math.random().toString(36).slice(2) + Date.now().toString(36);
              this._id = id;
              if (perm !== 'granted') { setTimeout(() => this._fire('error'), 0); return; }
              live.set(id, this);
              let icon = ''; try { icon = this.icon ? new URL(this.icon, location.href).href : ''; } catch (_) {}
              post('notify:show', [{ id, title: this.title, body: this.body, tag: this.tag, icon, silent: this.silent }])
                .then((ok) => this._fire(ok ? 'show' : 'error'), () => this._fire('error'));
            }
            _fire(type) { const e = new Event(type, { cancelable: true }); const f = this['on' + type]; if (typeof f === 'function') f.call(this, e); this.dispatchEvent(e); return e; }
            close() { if (live.delete(this._id)) { post('notify:close', [this._id]); this._fire('close'); } }
            static get permission() { return perm; }
            static get maxActions() { return 0; }
            static requestPermission(cb) {
              const done = (p) => { perm = p; if (typeof cb === 'function') cb(p); return p; };
              if (perm !== 'default') return Promise.resolve(done(perm));
              // seulement après un clic / une touche (pas de fenêtre de demande à l'ouverture d'un site)
              if (navigator.userActivation && !navigator.userActivation.isActive) return Promise.resolve(done('default'));
              return post('notify:request', []).then((p) => done(p || 'default'), () => done('default'));
            }
          }
          Object.defineProperty(window, 'Notification', { value: HeonNotification, writable: true, configurable: true });
          // service workers (Messenger…) : affiché comme une notification de la page ; le clic ramène sur l'onglet
          if (window.ServiceWorkerRegistration) {
            ServiceWorkerRegistration.prototype.showNotification = function (title, opts) {
              if (perm !== 'granted') return Promise.reject(new TypeError('No notification permission'));
              new HeonNotification(title, opts); return Promise.resolve();
            };
            ServiceWorkerRegistration.prototype.getNotifications = function () { return Promise.resolve([...live.values()]); };
          }
          if (navigator.permissions && navigator.permissions.query) {
            const q = navigator.permissions.query.bind(navigator.permissions);
            navigator.permissions.query = (d) => d && d.name === 'notifications'
              ? Promise.resolve({ state: perm === 'default' ? 'prompt' : perm, onchange: null, addEventListener() {}, removeEventListener() {} })
              : q(d);
          }
          // clic sur la notification (appelé par Héon)
          Object.defineProperty(window, '__heonNotifyClick', { value: (id) => {
            const n = live.get(id); if (!n) return;
            const e = n._fire('click'); if (!e.defaultPrevented) window.focus();
          } });
        })();
        """
    }

    static var grantedOrigins: [String] { Permissions.shared.map.filter { $0.key.hasSuffix("|notifications") && $0.value }.map { String($0.key.dropLast(14)) } }
    static var deniedOrigins: [String] { Permissions.shared.map.filter { $0.key.hasSuffix("|notifications") && !$0.value }.map { String($0.key.dropLast(14)) } }

    // MARK: pont (monde de la page)
    func handle(_ ch: String, args: [Any], view v: HeonWebView, origin o: WKSecurityOrigin, reply: @escaping (Any?, String?) -> Void) {
        let origin = Permissions.originString(o)
        let allowedHere = !v.privateMode && (o.protocol == "https" || WebEngine.isLocal(o.host))
        switch ch {
        case "notify:request":
            guard allowedHere else { return reply("denied", nil) }
            Permissions.shared.ask(origin: o, kind: "notifications", window: v.window) { ok in
                reply(ok ? "granted" : "denied", nil)
                if ok { self.authorize { _ in } }
            }
        case "notify:show":
            guard allowedHere, Permissions.shared.get(origin, "notifications") == true, let d = args.first as? [String: Any] else { return reply(false, nil) }
            show(d, tabId: v.tabId, host: o.host) { reply($0, nil) }
        case "notify:close":
            if let id = args.first as? String { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) }
            reply(nil, nil)
        default: reply(nil, nil)
        }
    }

    private func authorize(_ done: @escaping (Bool) -> Void) {
        if let a = authorized { return done(a) }
        // auto-test : pas de fenêtre « autoriser les notifications » de macOS sur l'écran de l'utilisateur
        if ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil { return done(false) }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            DispatchQueue.main.async { self.authorized = ok; done(ok) }
        }
    }

    /// Dernière notification affichée (pour l'auto-test).
    private(set) var lastShown: (title: String, tabId: String)?

    private func show(_ d: [String: Any], tabId: String, host: String, done: @escaping (Bool) -> Void) {
        lastShown = (d["title"] as? String ?? "", tabId)
        authorize { ok in
            guard ok, let id = d["id"] as? String else { return done(ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil) }
            let content = UNMutableNotificationContent()
            content.title = String((d["title"] as? String ?? "").prefix(200))
            content.body = String((d["body"] as? String ?? "").prefix(600))
            content.subtitle = host.replacingOccurrences(of: "www.", with: "")
            if !(d["silent"] as? Bool ?? false) { content.sound = .default }
            let tag = d["tag"] as? String ?? ""
            content.threadIdentifier = host
            content.userInfo = ["tabId": tabId, "id": id]
            // même « tag » : la nouvelle remplace l'ancienne (comme dans Chrome)
            let ident = tag.isEmpty ? id : "\(host)#\(tag)"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: ident, content: content, trigger: nil)) { err in
                DispatchQueue.main.async { done(err == nil) }
            }
        }
    }

    // MARK: clic sur la notification → l'onglet, et l'événement « click » dans la page
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let tabId = info["tabId"] as? String ?? "", id = info["id"] as? String ?? ""
        DispatchQueue.main.async {
            NSApp.activate()
            let c = AppDelegate.shared.windows.first(where: { Store.shared.state.spaceOf(tabId) == $0.model.spaceId }) ?? AppDelegate.shared.main
            c.window?.makeKeyAndOrderFront(nil)
            if Store.shared.tab(tabId) != nil { c.select(tabId) }
            WebEngine.shared.existing(tabId)?.evaluateJavaScript("window.__heonNotifyClick && window.__heonNotifyClick(\(Self.js(id)))", in: nil, in: .page) { _ in }
            done()
        }
    }
    /// Héon au premier plan : la notification s'affiche quand même (sauf si on regarde déjà cet onglet).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let tabId = n.request.content.userInfo["tabId"] as? String ?? ""
        DispatchQueue.main.async {
            let looking = NSApp.isActive && AppDelegate.shared.visibleIds.contains(tabId)
            done(looking ? [] : [.banner, .sound, .list])
        }
    }
    private static func js(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "''"
    }
}
