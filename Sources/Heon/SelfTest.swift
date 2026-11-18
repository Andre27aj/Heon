// Héon — auto-test de l'interface (HEON_SELFTEST=1, lancé par scripts/selftest.sh avant chaque publication).
// Rejoue les scénarios qui ont déjà cassé (fermeture, split view, son, Peek, Little Héon, ⌘W en boucle) dans une
// copie de test avec un dossier de données vide. Résultat sur la sortie d'erreur, puis l'app quitte avec 0 (tout passe) ou 1.
import AppKit
import WebKit
import HeonCore

@MainActor
enum SelfTest {
    private static var failures: [String] = []
    private static var passed = 0
    private static weak var kept: NSView?

    static var enabled: Bool { ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil }

    private static func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; Log.w("✓ \(name)") } else { failures.append(name); Log.w("✗ \(name) \(detail())") }
    }
    private static func page(_ s: String) -> String { "data:text/html," + (s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
    private static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func runIfAsked() {
        guard enabled else { return }
        Task { @MainActor in
            await wait(2)
            await run()
            Log.w("AUTO-TEST : \(passed) ok, \(failures.count) échec(s)\(failures.isEmpty ? "" : " — " + failures.joined(separator: ", "))")
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    private static func run() async {
        let a = AppDelegate.shared!, s = Store.shared, e = WebEngine.shared
        let c = a.main
        // 0. au lancement : aucune page ouverte d'office
        check(c.activeTab == nil, "lancement sans page ouverte", "actif=\(c.activeTab ?? "-")")

        // 1. ouvrir puis fermer des onglets : jamais de boucle, toujours un onglet déjà ouvert ou rien
        for i in 1...3 { c.open(page("<title>T\(i)</title>")); await wait(0.6) }
        var guardN = 0
        while let id = c.activeTab, guardN < 10 { c.close(id); guardN += 1; await wait(0.2) }
        check(guardN == 3 && c.activeTab == nil, "⌘W jusqu'au bout sans boucle", "fermetures=\(guardN)")

        // 2. split view : fermer une moitié garde l'autre, sans split fantôme
        c.open(page("<title>A</title>")); await wait(0.6)
        let ta = c.activeTab ?? ""
        c.open(page("<title>B</title>")); await wait(0.6)
        let tb = c.activeTab ?? ""
        a.split(ta, tb); await wait(0.5)
        check(s.state.split != nil, "split view ouvert")
        c.close(tb); await wait(0.5)
        check(c.activeTab == ta && s.state.split == nil, "fermer une moitié du split", "actif=\(c.activeTab ?? "-") split=\(s.state.split != nil)")

        // 3. onglet épinglé dans un split : mis en veille, split quitté
        c.open(page("<title>P</title>")); await wait(0.6)
        let tp = c.activeTab ?? ""
        s.togglePin(tp)
        a.split(tp, ta); await wait(0.5)
        c.select(tp); await wait(0.3)
        c.close(tp); await wait(0.5)
        check(s.state.split == nil && e.existing(tp) == nil && s.tab(tp) != nil, "épinglé dans un split : veille + split quitté",
              "split=\(s.state.split != nil) vivant=\(e.existing(tp) != nil)")
        s.togglePin(tp)

        // 4. réglage split view coupé : plus de split
        s.mutate { $0.settings.splitView = false }
        a.splitWith(tp); await wait(0.3)
        check(s.state.split == nil, "split view désactivé")
        s.mutate { $0.settings.splitView = true }

        // 5. fermer une page qui joue du son : la page est libérée ou vidée
        let html = "<title>son</title><script>const r=8000,n=r,b=new ArrayBuffer(44+n*2),d=new DataView(b);const w=(o,s)=>{for(let i=0;i<s.length;i++)d.setUint8(o+i,s.charCodeAt(i))};w(0,'RIFF');d.setUint32(4,36+n*2,true);w(8,'WAVEfmt ');d.setUint32(16,16,true);d.setUint16(20,1,true);d.setUint16(22,1,true);d.setUint32(24,r,true);d.setUint32(28,r*2,true);d.setUint16(32,2,true);d.setUint16(34,16,true);w(36,'data');d.setUint32(40,n*2,true);for(let i=0;i<n;i++)d.setInt16(44+i*2,Math.sin(i/r*2*Math.PI*440)*3000,true);const au=new Audio(URL.createObjectURL(new Blob([b],{type:'audio/wav'})));au.loop=true;au.volume=0.01;au.play();</script>"
        c.open(page(html)); await wait(3)
        let ts = c.activeTab ?? ""
        check(e.runtime(ts).playing, "page qui joue du son détectée")
        kept = c.activeWebView
        c.close(ts); await wait(1.5)
        let blank = (kept as? WKWebView).map { $0.url == nil || $0.url?.absoluteString == "about:blank" } ?? true
        check(kept == nil || blank, "fermer une page coupe le son", "vue encore là, url=\((kept as? WKWebView)?.url?.absoluteString ?? "-")")

        // 6. Peek → onglet (⌘O)
        Peek.open(url: page("<title>peek</title>"), from: c); await wait(1.5)
        check(Peek.current != nil, "Peek s'ouvre")
        let before = s.state.allTabIds.count
        Peek.current?.keep(); await wait(0.8)
        check(Peek.current == nil && s.state.allTabIds.count == before + 1 && c.activeTab != nil, "Peek → onglet")

        // 7. Little Héon → onglet
        Little.open(URL(string: page("<title>little</title>"))!); await wait(1.5)
        let lw = LittleWindow.all.last
        check(lw != nil, "Little Héon s'ouvre")
        let before2 = s.state.allTabIds.count
        lw?.openInHeon(spaceId: nil); await wait(0.8)
        check(LittleWindow.all.isEmpty && s.state.allTabIds.count == before2 + 1, "Little Héon → onglet")

        // 8. Little Héon fermé : rien ne reste
        Little.open(URL(string: page("<title>x</title>"))!); await wait(1)
        LittleWindow.all.last?.close(); await wait(0.5)
        check(LittleWindow.all.isEmpty, "Little Héon se ferme")

        // 9. rouvrir le dernier onglet fermé (⇧⌘T)
        let n0 = s.state.allTabIds.count
        if let id = c.activeTab { c.close(id) }
        await wait(0.4)
        a.reopenTab(); await wait(0.6)
        check(s.state.allTabIds.count == n0, "⇧⌘T rouvre l'onglet fermé")
    }
}
