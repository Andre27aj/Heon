// Héon — pop-ups de pub : quand une page ouvre un nouvel onglet, faut-il le laisser s'ouvrir ?
// Cas visés : lecteurs vidéo (sites de vidéos…) dont chaque clic ouvre un onglet de pub, régies « popunder »,
// iframes de pub. Restent permis : liens du même site, connexions (Google, Apple, PayPal…), liens ordinaires.
import Foundation

public enum PopupGuard {
    /// Régies et redirections de pub qui ouvrent des onglets (popunder / onclick).
    public static let adHosts: [String] = [
        "popads.net", "popcash.net", "propellerads.com", "propellerclick.com", "adsterra.com", "adsterratech.com",
        "exoclick.com", "exosrv.com", "juicyads.com", "clickadu.com", "hilltopads.net", "hilltopads.com", "adcash.com",
        "admaven.com", "ad-maven.com", "onclickads.net", "onclickalgo.com", "onclkds.com", "popmyads.com", "trafficjunky.net",
        "trafficstars.com", "tsyndicate.com", "doubleclick.net", "googleadservices.com", "adnxs.com", "revcontent.com",
        "mgid.com", "galaksion.com", "richads.com", "pushground.com", "evadav.com", "monetag.com", "a-ads.com",
        "highperformanceformat.com", "highcpmgate.com", "profitablegatecpm.com", "realsrv.com", "displayvertising.com",
        "1xbet.com", "go2cloud.org", "clickaine.com", "zeydoo.com",
    ]

    /// Domaine « du site » (approximatif : deux derniers niveaux, trois pour co.uk, com.br…).
    public static func site(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
        let p = h.split(separator: ".")
        guard p.count > 2 else { return h }
        let two = p.suffix(2).joined(separator: ".")
        let short = ["co.uk", "com.br", "co.jp", "com.au", "co.in", "com.tr", "com.mx", "co.za"]
        return short.contains(two) ? p.suffix(3).joined(separator: ".") : two
    }

    public static func isAd(_ host: String) -> Bool { adHosts.contains { URLs.hostMatches(host, $0) } }

    /// Fenêtre de connexion / paiement : toujours permise.
    public static func isAuth(_ url: String) -> Bool {
        let u = url.lowercased()
        let host = URLComponents(string: u)?.host ?? ""
        if ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com", "github.com", "facebook.com",
            "paypal.com", "stripe.com", "discord.com", "twitter.com", "x.com", "id.twitch.tv", "steamcommunity.com"].contains(where: { URLs.hostMatches(host, $0) }) { return true }
        return u.range(of: #"oauth|/authorize|openid|/sso[/?]|/signin|/login|/connect/|checkout|/auth[/?]"#, options: .regularExpression) != nil
    }

    /// - openerTop : site de la page de l'onglet ; frameHost : site de la frame qui ouvre (iframe éventuelle) ;
    ///   pressOnVideo : le clic qui a déclenché l'ouverture était sur une vidéo (ou un calque posé dessus).
    public static func shouldBlock(target: String, openerTop: String, frameHost: String, frameIsMain: Bool, pressOnVideo: Bool) -> Bool {
        let th = URLs.hostOf(target)
        let top = site(openerTop), fr = site(frameHost.isEmpty ? openerTop : frameHost)
        // page vide (la pub y écrit son adresse ensuite) : refusée depuis une iframe d'un autre site ou après un clic sur une vidéo
        if th.isEmpty { return (!frameIsMain && fr != top) || pressOnVideo }
        if isAd(th) { return true }
        if site(th) == top || site(th) == fr { return false }
        if isAuth(target) { return false }
        if pressOnVideo { return true }
        // une iframe d'un autre site (pub, lecteur embarqué) qui ouvre encore un troisième site
        if !frameIsMain && fr != top { return true }
        return false
    }
}
