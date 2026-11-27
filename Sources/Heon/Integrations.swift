// Héon — mode batterie (Labs : moins de travail en arrière-plan sur batterie faible, gain mesuré)
// et ce que Héon joue exposé à AppleScript (NotchIsland, Raccourcis…).
import AppKit
import IOKit.ps
import WebKit
import HeonCore

// MARK: - Mode batterie
/// Labs. Réglage dans addons.json (raw « batteryMode ») : "off" (par défaut), "auto" (sur batterie sous 30 %), "battery" (dès qu'on est sur batterie).
/// Actif : onglets en arrière-plan mis en veille après 2 min, vidéos muettes des onglets cachés en pause, YouTube en 480p,
/// plus de pages préparées d'avance. Le gain affiché est mesuré (vitesse de décharge avant / après), jamais inventé.
@MainActor
final class BatteryMode {
    static let shared = BatteryMode()
    private(set) var onBattery = false
    private(set) var percent = 100.0
    private(set) var active = false
    private(set) var slept = 0
    fileprivate(set) var paused = 0
    private var samples: [(at: Date, pct: Double)] = []
    private var activatedAt: Date?
    private var rateBefore: Double?          // % par heure avant l'activation
    private var gainShown = false
    private var timer: Timer?
    private var source: CFRunLoopSource?

    static let threshold = 30.0
    var setting: String {
        get { Store.shared.addons.raw["batteryMode"] as? String ?? "off" }
        set { Store.shared.addons.raw["batteryMode"] = newValue; Store.shared.addons.save(); refresh() }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { BatteryMode.shared.refresh() } }
        // changement d'alimentation (branché / débranché) : réaction immédiate
        if let s = IOPSNotificationCreateRunLoopSource({ _ in DispatchQueue.main.async { MainActor.assumeIsolated { BatteryMode.shared.refresh() } } }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .defaultMode)
            source = s
        }
        refresh()
    }

    private func read() {
        // copie de test : batterie simulée (HEON_BATTERY_FAKE=18 → sur batterie à 18 %)
        if let f = ProcessInfo.processInfo.environment["HEON_BATTERY_FAKE"], let p = Double(f), ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil {
            onBattery = true; percent = p; return
        }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { onBattery = false; return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            onBattery = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            let cur = d[kIOPSCurrentCapacityKey] as? Double ?? 100, mx = max(d[kIOPSMaxCapacityKey] as? Double ?? 100, 1)
            percent = cur / mx * 100
            return
        }
        onBattery = false   // Mac de bureau : pas de batterie
    }

    func refresh() {
        read()
        if onBattery { samples.append((Date(), percent)) } else { samples.removeAll() }
        samples.removeAll { Date().timeIntervalSince($0.at) > 3 * 3600 }
        let want: Bool
        switch setting {
        case "battery": want = onBattery
        case "off": want = false
        default: want = onBattery && percent <= Self.threshold
        }
        if want != active {
            active = want
            if want {
                activatedAt = Date(); slept = 0; paused = 0; gainShown = false
                rateBefore = Self.rate(samples.filter { Date().timeIntervalSince($0.at) < 1800 })
                Prerender.shared.cancel()
                AppDelegate.shared.focused?.model.show(T("Mode batterie activé ({0} %) : moins de travail en arrière-plan", Int(percent.rounded())), seconds: 4)
            } else { activatedAt = nil; rateBefore = nil }
        }
        if active { apply() }
        if active, !gainShown, let g = gainedMinutes, g >= 5 {
            gainShown = true
            AppDelegate.shared.focused?.model.show(T("Mode batterie : ≈ {0} min d’autonomie gagnées (mesuré)", g), seconds: 5)
        }
    }

    /// Vitesse de décharge (% par heure) sur des mesures couvrant au moins 10 min et 1 %.
    static func rate(_ s: [(at: Date, pct: Double)]) -> Double? {
        guard let a = s.first, let b = s.last, b.at.timeIntervalSince(a.at) >= 600, a.pct - b.pct >= 1 else { return nil }
        return (a.pct - b.pct) / (b.at.timeIntervalSince(a.at) / 3600)
    }
    /// Minutes d'autonomie gagnées : autonomie restante au rythme d'après moins celle au rythme d'avant.
    var gainedMinutes: Int? {
        guard active, let at = activatedAt, let before = rateBefore, before > 0,
              let after = Self.rate(samples.filter { $0.at >= at }), after > 0, after < before else { return nil }
        return Int((percent / after - percent / before) * 60)
    }

    private func apply() {
        let a = AppDelegate.shared!, e = WebEngine.shared, s = Store.shared
        let visible = a.visibleIds
        let now = nowMs()
        for id in e.liveIds where !visible.contains(id) {
            guard let t = s.tab(id) else { continue }
            let rt = e.runtime(id)
            if rt.playing || rt.camera || rt.microphone || a.windows.contains(where: { $0.model.miniTab == id }) { continue }
            if s.rules.isKeepAlive(t.url, extra: s.settings.keepAlive) { continue }
            if now - max(t.lastActive, rt.warmedAt) > 120_000 { e.destroy(id); slept += 1; continue }
            // vidéos muettes (aperçus, fonds animés) d'un onglet caché : en pause
            e.existing(id)?.evaluateJavaScript("(() => { let n = 0; document.querySelectorAll('video').forEach(v => { if (!v.paused && (v.muted || v.volume === 0)) { v.pause(); n++ } }); return n })()", in: nil, in: .page) { r in
                if case .success(let n) = r, let n = n as? Int, n > 0 { MainActor.assumeIsolated { BatteryMode.shared.paused += n } }
            }
        }
        // YouTube affiché : 480p au plus (le décodage vidéo est le plus gros consommateur)
        for id in visible where URLs.hostMatches(URLs.hostOf(s.tab(id)?.url ?? ""), "youtube.com") {
            e.existing(id)?.evaluateJavaScript("(() => { const p = document.getElementById('movie_player'); if (p && p.setPlaybackQualityRange) p.setPlaybackQualityRange('large', 'large'); })()", in: nil, in: .page) { _ in }
        }
    }

    var status: String {
        if setting == "off" { return "" }
        if !onBattery { return T("Sur secteur : inactif.") }
        if !active { return T("Inactif (batterie {0} %).", Int(percent.rounded())) }
        var parts = [T("Actif (batterie {0} %)", Int(percent.rounded())), T("{0} onglets en veille", slept), T("{0} vidéos en pause", paused)]
        parts.append(gainedMinutes.map { T("≈ {0} min gagnées (mesuré)", $0) } ?? T("gain en cours de mesure (15 min)"))
        return parts.joined(separator: " · ")
    }
}

/// Prévient les autres apps (NotchIsland…) que ce qui joue a changé, comme Spotify et Musique le font.
enum PlayerInfo {
    static func changed() {
        DistributedNotificationCenter.default().postNotificationName(.init("com.andre.arco.playerInfo"), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

// MARK: - Ce que Héon joue, pour AppleScript (NotchIsland lit « player state », « now playing title »… comme pour Spotify)
extension AppDelegate {
    var scriptMediaTab: String? { Player.target(excluding: nil) }
    @objc var scriptPlayerState: String {
        guard let id = scriptMediaTab else { return "stopped" }
        return WebEngine.shared.runtime(id).playing ? "playing" : "paused"
    }
    @objc var scriptNowTitle: String {
        guard let id = scriptMediaTab else { return "" }
        let t = WebEngine.shared.runtime(id).mediaTitle
        return t.isEmpty ? store.label(id) : t
    }
    @objc var scriptNowArtist: String {
        guard let id = scriptMediaTab else { return "" }
        let a = WebEngine.shared.runtime(id).mediaArtist
        return a.isEmpty ? URLs.hostOf(store.tab(id)?.url ?? "") : a
    }
    @objc var scriptNowArtwork: String { scriptMediaTab.map { WebEngine.shared.runtime($0).mediaArtwork } ?? "" }
    @objc var scriptNowSite: String { scriptMediaTab.map { URLs.hostOf(store.tab($0)?.url ?? "") } ?? "" }
}

import SwiftUI
/// Réglages › Labs : fonctions expérimentales, désactivées par défaut.
struct LabsPane: View {
    @State private var agent = Labs.agent
    var body: some View {
        Text(T("Fonctions expérimentales : utiles mais encore fragiles. Elles restent désactivées tant que tu ne les actives pas ici."))
            .font(.caption).foregroundStyle(.secondary)
        Section(title: T("Agent IA"), icon: "figure.walk.motion") {
            Toggle(T("Activer l’agent IA (⌥⌘A)"), isOn: $agent).onChange(of: agent) { Labs.agent = agent }
            Text(T("Tu confies une tâche, l’IA réglée dans Héon pilote un onglet visible. Elle te demande avant de payer, envoyer, s’abonner ou supprimer, et ne tape jamais de mot de passe. Échoue souvent sur les sites compliqués."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(title: T("Mode batterie"), icon: "battery.25") {
            BatterySection()
        }
    }
}

enum Labs {
    static var agent: Bool {
        get { Store.shared.addons.raw["labsAgent"] as? Bool ?? false }
        set {
            Store.shared.addons.raw["labsAgent"] = newValue; Store.shared.addons.save()
            AppDelegate.shared.buildMenu()
        }
    }
}

struct BatterySection: View {
    @State private var mode = BatteryMode.shared.setting
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(T("Mode batterie"), selection: $mode) {
                Text(T("Désactivé")).tag("off"); Text(T("Automatique (sous 30 %)")).tag("auto"); Text(T("Dès que le Mac est sur batterie")).tag("battery")
            }.onChange(of: mode) { BatteryMode.shared.setting = mode }
            Text(T("Onglets en arrière-plan mis en veille après 2 min, vidéos muettes cachées en pause, YouTube en 480p, rien de préparé d’avance.") + " " + BatteryMode.shared.status)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
