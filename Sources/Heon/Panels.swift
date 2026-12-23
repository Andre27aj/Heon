// Héon — fenêtres secondaires : réglages, addons et sécurité (listes du bloqueur), mots de passe,
// téléchargements, bibliothèque, raccourcis, effacer les données, espace, Boost, extensions, bienvenue.
import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import HeonCore

enum PanelKind: Hashable {
    case settings, addons, passwords, autofill, downloads, library, shortcuts, clearData, extensions, welcome, taskManager
    case space(String), boost(String), module(String)
    var title: String {
        switch self {
        case .settings: return T("Réglages")
        case .addons: return T("Addons et sécurité")
        case .passwords: return T("Mots de passe")
        case .autofill: return T("Adresses et cartes")
        case .downloads: return T("Téléchargements")
        case .taskManager: return T("Gestionnaire de tâches")
        case .library: return T("Bibliothèque")
        case .shortcuts: return T("Raccourcis clavier")
        case .clearData: return T("Effacer les données de navigation")
        case .extensions: return T("Extensions")
        case .welcome: return T("Bienvenue dans Héon")
        case .space: return T("Modifier l’espace")
        case .boost(let h): return T("Boost — {0}", h)
        case .module(let id): return id.isEmpty ? T("Nouvelle extension") : T("Extension — {0}", id)
        }
    }
}

enum Panels {
    static var open: [PanelKind: NSWindow] = [:]
    /// Échap ferme les fenêtres secondaires (Réglages, mots de passe…) ; coupé pendant l'enregistrement d'un raccourci
    static var escapeCloses = true

    static func show(_ kind: PanelKind) {
        if let w = open[kind] { w.makeKeyAndOrderFront(nil); return }
        let view: AnyView
        var size = NSSize(width: 620, height: 560)
        switch kind {
        case .settings: view = AnyView(SettingsView())
        case .addons: view = AnyView(AddonsView()); size.height = 640
        case .passwords: view = AnyView(PasswordsView())
        case .autofill: view = AnyView(AutofillView()); size.height = 600
        case .downloads: view = AnyView(DownloadsView()); size = NSSize(width: 520, height: 480)
        case .taskManager: view = AnyView(TaskManagerView()); size = NSSize(width: 620, height: 440)
        case .library: view = AnyView(LibraryView()); size = NSSize(width: 760, height: 600)
        case .shortcuts: view = AnyView(ShortcutsView()); size.height = 640
        case .clearData: view = AnyView(ClearDataView()); size = NSSize(width: 460, height: 360)
        case .extensions: view = AnyView(ExtensionsView())
        case .welcome: view = AnyView(WelcomeView()); size = NSSize(width: 640, height: 600)
        case .space(let id): view = AnyView(SpaceEditor(spaceId: id)); size = NSSize(width: 480, height: 720)
        case .boost(let h): view = AnyView(BoostEditor(host: h)); size = NSSize(width: 560, height: 600)
        case .module(let id): view = AnyView(UserModuleEditor(moduleId: id)); size = NSSize(width: 640, height: 720)
        }
        if case .settings = kind { size = NSSize(width: 780, height: 600) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = kind.title
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        // même habillage que la fenêtre de Héon : verre translucide teinté par l'espace, interrupteurs à sa couleur
        w.contentViewController = NSHostingController(rootView: PanelChrome { view }.environment(Store.shared).frame(minWidth: 380, minHeight: 300))
        w.setContentSize(size)
        if let main = AppDelegate.shared.focused?.window { w.setFrameOrigin(NSPoint(x: main.frame.midX - size.width / 2, y: main.frame.midY - size.height / 2)) } else { w.center() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in open[kind] = nil }
        open[kind] = w
        w.makeKeyAndOrderFront(nil)
    }
    static func close(_ kind: PanelKind) { open[kind]?.close() }
}

/// Fond des fenêtres secondaires : verre translucide + léger dégradé de la couleur de l'espace actif.
struct PanelChrome<C: View>: View {
    @Environment(Store.self) var store
    @ViewBuilder let content: C
    var body: some View {
        let accent = PanelStyle.accent(store)
        content
            .padding(.top, 18) // sous la barre de titre transparente
            .tint(accent)
            .toggleStyle(RowSwitch())
            .focusEffectDisabled()
            .scrollContentBackground(.hidden)
            .background {
                ZStack {
                    VisualEffect(material: .sidebar)
                    LinearGradient(colors: [accent.opacity(0.20), accent.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }.ignoresSafeArea()
            }
    }
}

/// Interrupteur aligné à droite de la ligne (comme les Réglages Système), libellé à gauche.
struct RowSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

enum PanelStyle {
    static func accent(_ store: Store) -> Color {
        let sp = store.space(store.state.activeSpaceId)
        return Color(nsColor: NSColor(hex: sp?.color ?? "#8B5CF6"))
    }
}

/// Carte de réglages : comme les lignes de la sidebar (coins arrondis, verre clair, liseré fin).
struct Section<C: View>: View {
    let title: String
    var icon: String? = nil
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.tint) }
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
    }
}

// MARK: - Réglages
struct SettingsView: View {
    @Environment(Store.self) var store
    @State private var lang = Prefs.lang
    @State private var keepAliveText = ""
    @State private var calendar = ""
    @State private var aiKey = ""
    @State private var codexStatus: String? = nil
    @State private var codexBusy = false
    @State private var openRouterSigned = false
    @State private var openRouterWaiting = false
    @State private var localModels: [String]? = nil
    @State private var syncPass = ""
    @State private var memTick = 0
    @State private var camera = Store.shared.addons.camera

    enum Pane: CaseIterable { case general, appearance, tabs, links, calendar, passwords, screenTime, sync, ai, data, labs }
    @State private var pane = ProcessInfo.processInfo.environment["HEON_SETTINGS_PANE"] == "appearance" ? Pane.appearance
        : ProcessInfo.processInfo.environment["HEON_SETTINGS_PANE"] == "screentime" ? Pane.screenTime
        : ProcessInfo.processInfo.environment["HEON_SETTINGS_PANE"] == "passwords" ? Pane.passwords
        : (ProcessInfo.processInfo.environment["HEON_AI_PROVIDER"] == nil ? Pane.general : Pane.ai)
    private func info(_ p: Pane) -> (title: String, icon: String) {
        switch p {
        case .general: return (T("Général"), "gearshape")
        case .appearance: return (T("Apparence"), "paintpalette")
        case .tabs: return (T("Onglets"), "square.on.square")
        case .links: return (T("Liens des autres apps"), "arrow.up.forward.app")
        case .calendar: return (T("Agenda en direct"), "calendar")
        case .sync: return (T("Synchro iCloud (chiffrée)"), "icloud")
        case .ai: return (T("IA (facultatif)"), "sparkles")
        case .passwords: return (T("Mots de passe"), "key")
        case .screenTime: return (T("Temps d’écran"), "hourglass")
        case .labs: return (T("Labs (expérimental)"), "flask")
        case .data: return (T("Données"), "externaldrive")
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // navigation comme la sidebar de Héon : lignes arrondies, icône + titre
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Pane.allCases, id: \.self) { p in
                    let i = info(p)
                    let sel = pane == p
                    HStack(spacing: 9) {
                        Image(systemName: i.icon).font(.system(size: 13, weight: .medium)).frame(width: 18).foregroundStyle(sel ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        Text(i.title).font(.system(size: 13, weight: sel ? .semibold : .regular)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(sel ? Color.primary.opacity(0.09) : .clear))
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { pane = p } }
                }
                Spacer()
                Text("Héon \(appVersion())").font(.caption2).foregroundStyle(.tertiary).padding(.leading, 10)
            }
            .padding(10)
            .frame(width: 210)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(info(pane).title).font(.system(size: 22, weight: .bold)).padding(.bottom, 2)
                    paneContent
                }
                .padding(.horizontal, 22).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(0.025))
        }
    }

    @ViewBuilder var paneContent: some View {
        let s = store.state.settings
        switch pane {
        case .general:
                Section(title: T("Recherche et langue"), icon: "magnifyingglass") {
                    Picker(T("Moteur de recherche"), selection: bind(\.searchEngine)) {
                        ForEach(Engines.all, id: \.key) { Text($0.name).tag($0.key) }
                    }
                    Toggle(T("Suggestions de recherche pendant la frappe"), isOn: bind(\.searchSuggestions))
                    Picker(T("Langue"), selection: $lang) {
                        Text(T("Automatique (langue du Mac)")).tag("auto"); Text("Français").tag("fr"); Text("English").tag("en")
                    }
                    .onChange(of: lang) {
                        Prefs.lang = lang
                        let a = NSAlert(); a.messageText = T("Redémarrer Héon pour changer de langue ?")
                        a.addButton(withTitle: T("Redémarrer")); a.addButton(withTitle: T("Plus tard"))
                        if a.runModal() == .alertFirstButtonReturn { Relaunch.now() }
                    }
                    Button(T("Faire de Héon le navigateur par défaut")) { AppDelegate.shared.makeDefaultBrowser() }
                }
                Section(title: T("Caméra"), icon: "video") {
                    let names = Cameras.names()
                    Picker(T("Caméra des sites"), selection: $camera) {
                        Text(T("Celle que choisit le site")).tag("")
                        ForEach(names, id: \.self) { Text($0).tag($0) }
                        if !camera.isEmpty && !names.contains(camera) { Text(camera + " " + T("(débranchée)")).tag(camera) }
                    }
                    .onChange(of: camera) { Store.shared.addons.camera = camera; WebEngine.shared.addonsChanged() }
                    Text(T("Utilisée quand le site ne demande pas une caméra précise (le choix fait dans le site reste prioritaire). Recharge la page pour l’appliquer.")).font(.caption).foregroundStyle(.secondary)
                }
        case .tabs:
                Section(title: T("Onglets"), icon: "square.on.square") {
                    HStack {
                        Text(T("Archiver les onglets du jour inactifs après"))
                        Picker("", selection: bind(\.archiveAfterHours)) {
                            Text(T("Jamais")).tag(0.0); Text("12 h").tag(12.0); Text(T("24 h")).tag(24.0); Text(T("7 jours")).tag(168.0); Text(T("30 jours")).tag(720.0)
                        }.labelsHidden().frame(width: 120)
                    }
                    HStack {
                        Text(T("Mettre en veille les onglets inactifs après"))
                        Picker("", selection: bind(\.sleepAfterMinutes)) {
                            Text(T("Jamais")).tag(0.0); Text("15 min").tag(15.0); Text("30 min").tag(30.0); Text("1 h").tag(60.0); Text("4 h").tag(240.0)
                        }.labelsHidden().frame(width: 120)
                    }
                    Text(T("Jamais en veille : messageries, musique, agendas… (liste intégrée) et ces sites :")).font(.caption).foregroundStyle(.secondary)
                    TextField(T("ex. monsite.fr, outil.interne.com"), text: $keepAliveText)
                        .onAppear { keepAliveText = s.keepAlive.joined(separator: ", ") }
                        .onSubmit { saveKeepAlive() }
                    Toggle(T("Lueur de chargement autour de la page"), isOn: bind(\.glow))
                    Toggle(T("Split view (deux onglets côte à côte)"), isOn: Binding(get: { s.splitView }, set: { v in
                        store.mutate { $0.settings.splitView = v; if !v { $0.split = nil } }
                    }))
                    Toggle(T("Sons de l’interface"), isOn: bind(\.sounds))
                    Toggle(T("Astuces de raccourcis clavier"), isOn: bind(\.shortcutTips))
                }
        case .links:
                Section(title: T("Liens des autres apps"), icon: "arrow.up.forward.app") {
                    Picker(T("Un lien cliqué dans Mail, Discord… s’ouvre"), selection: bind(\.externalLinks)) {
                        Text(T("dans Little Héon")).tag("little"); Text(T("dans un onglet")).tag("tab")
                    }
                    ForEach(Array(s.linkRules.enumerated()), id: \.offset) { i, r in
                        HStack {
                            Text(r.host).frame(width: 180, alignment: .leading)
                            Text("→ " + (store.space(r.spaceId)?.name ?? "?")).foregroundStyle(.secondary)
                            Spacer()
                            Button { store.mutate { $0.settings.linkRules.remove(at: i) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                        }
                    }
                    Button(T("Ajouter une règle (tel site → tel espace)…")) { addRule() }
                }
        case .calendar:
                Section(title: T("Agenda en direct"), icon: "calendar") {
                    Text(T("Colle le lien ICS privé de ton agenda (Google Agenda › Paramètres › « Adresse secrète au format iCal », ou iCloud › Partager › Calendrier public). La prochaine réunion s’affiche en bas de la sidebar, avec « Rejoindre ».")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        SecureField("https://…/basic.ics", text: $calendar).onAppear { calendar = s.calendarURL }
                        Button(T("Enregistrer")) { store.mutate { $0.settings.calendarURL = calendar.trimmingCharacters(in: .whitespaces) }; LiveCalendar.shared.refresh() }
                    }
                }
        case .sync:
                Section(title: T("Synchro iCloud (chiffrée)"), icon: "icloud") {
                    Text(T("Tes espaces et onglets sont chiffrés sur ce Mac avec ta phrase secrète, puis déposés dans iCloud Drive. Sur un autre Mac, active la synchro avec la même phrase. Ni Apple ni personne d’autre ne peut les lire.")).font(.caption).foregroundStyle(.secondary)
                    if SyncService.shared.enabled {
                        HStack {
                            Label(SyncService.shared.status, systemImage: "checkmark.icloud").foregroundStyle(.secondary)
                            Spacer()
                            Button(T("Synchroniser maintenant")) { SyncService.shared.syncNow() }
                            Button(T("Désactiver")) { SyncService.shared.disable() }
                        }
                    } else {
                        HStack {
                            SecureField(T("Phrase secrète (au moins 12 caractères)"), text: $syncPass)
                            Button(T("Activer")) { SyncService.shared.enable(passphrase: syncPass); syncPass = "" }.disabled(syncPass.count < 12)
                        }
                        if !SyncService.shared.iCloudAvailable { Text(T("iCloud Drive n’est pas activé sur ce Mac.")).font(.caption).foregroundStyle(.orange) }
                    }
                }
        case .ai:
                ClaudeDesktopSection()
                Section(title: T("Fonctions IA"), icon: "sparkles") {
                    Text(T("Ranger et renommer les onglets, résumer une page, poser une question dans ⌘T. Rien n’est envoyé tant que ce n’est pas activé, et seulement quand tu le demandes.")).font(.caption).foregroundStyle(.secondary)
                    Toggle(T("Activer les fonctions IA"), isOn: bind(\.aiEnabled))
                }
                Section(title: T("Onglets et liens"), icon: "text.badge.star") {
                    Toggle(T("Titres d’onglets courts (écrits par l’IA)"), isOn: bind(\.aiShortTitles))
                    Text(T("Les nouveaux onglets aux titres à rallonge reçoivent un titre de 2 à 5 mots. Un onglet que tu as renommé n’est jamais touché.")).font(.caption).foregroundStyle(.secondary)
                    Toggle(T("Aperçu des liens (⇧ au survol)"), isOn: Binding(get: { store.addons.on("linkPreview") }, set: { v in
                        store.addons.setState("linkPreview", v ? .active : .available); WebEngine.shared.addonsChanged(); memTick += 1 }))
                    Text(T("Garde ⇧ appuyé sur un lien : Héon lit la page (sans tes cookies) et l’IA la résume, sans l’ouvrir.")).font(.caption).foregroundStyle(.secondary)
                    Text(T("Cherche pour moi : tape ta question dans ⌘T puis ⌥↩. Héon cherche sur DuckDuckGo, lit les meilleurs sites et répond en citant ses sources.")).font(.caption).foregroundStyle(.secondary)
                }
                Section(title: T("Mémoire"), icon: "brain") {
                    Toggle(T("L’IA se souvient de toi"), isOn: bind(\.aiMemory))
                    Text(T("Dis-lui « retiens que… » (ou parle-lui de tes préférences) : elle s’en souvient dans les conversations suivantes. Rien n’est retenu dans un espace privé.")).font(.caption).foregroundStyle(.secondary)
                    let mem = AIMemory.items
                    if mem.isEmpty {
                        Text(T("Rien de retenu pour l’instant.")).font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(mem) { m in
                            HStack(alignment: .top) {
                                Text(m.text).font(.callout).textSelection(.enabled)
                                Spacer()
                                Button { AIMemory.remove(m.id); memTick += 1 } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(T("Oublier"))
                            }
                        }
                        Button(T("Tout oublier"), role: .destructive) { AIMemory.clear(); memTick += 1 }
                    }
                }
                .id(memTick)
                Section(title: T("Modèle"), icon: "cpu") {
                    Picker(T("Fournisseur"), selection: bind(\.aiProvider)) {
                        Text(T("Sur ce Mac")).tag("local")
                        Text("OpenRouter").tag("openrouter")
                        Text("Codex").tag("codex")
                        Text(T("Clé Claude")).tag("claude")
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(providerHint(store.state.settings.aiProvider)).font(.caption).foregroundStyle(.secondary)
                }
                if store.state.settings.aiProvider == "codex" {
                    Section(title: T("Compte ChatGPT (via Codex)"), icon: "person.crop.circle") {
                        let installed = Codex.binary != nil
                        let ok = codexStatus.map { !$0.localizedCaseInsensitiveContains("not logged") } ?? false
                        HStack(spacing: 8) {
                            Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.circle").foregroundStyle(ok ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                            Text(!installed ? T("Codex n’est pas installé sur ce Mac") : codexStatus.map(codexLabel) ?? T("Vérification…")).font(.system(size: 13, weight: .medium))
                            if codexBusy { ProgressView().controlSize(.small) }
                        }
                        HStack {
                            if installed {
                                Button(ok ? T("Changer de compte…") : T("Se connecter avec ChatGPT…")) {
                                    codexBusy = true
                                    Task { _ = await Codex.login(); codexStatus = await Codex.status(); codexBusy = false }
                                }.disabled(codexBusy)
                            } else {
                                Button(T("Installer Codex…")) { NSWorkspace.shared.open(URL(string: "https://developers.openai.com/codex/cli")!) }
                                Button(T("Vérifier à nouveau")) { Task { codexStatus = await Codex.status() } }
                            }
                            Spacer()
                        }
                        Text(T("Héon passe par Codex, l’outil officiel d’OpenAI : les demandes sont comptées sur ton abonnement ChatGPT (Plus, Pro…) et Héon ne voit jamais ton identifiant. Codex s’installe avec « npm i -g @openai/codex » ou « brew install codex »."))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .task { codexStatus = await Codex.status() }
                } else if store.state.settings.aiProvider == "openrouter" {
                    Section(title: T("Compte OpenRouter"), icon: "person.crop.circle") {
                        let ok = openRouterSigned
                        HStack(spacing: 8) {
                            Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.circle").foregroundStyle(ok ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                            Text(ok ? T("Connecté — clé gardée dans le trousseau") : openRouterWaiting ? T("En attente de la connexion sur openrouter.ai…") : T("Pas encore connecté")).font(.system(size: 13, weight: .medium))
                        }
                        HStack {
                            Button(ok ? T("Se reconnecter…") : T("Se connecter avec OpenRouter…")) {
                                openRouterWaiting = true
                                OpenRouter.ended = { k, _ in openRouterWaiting = false; openRouterSigned = k || OpenRouter.hasKey }
                                OpenRouter.start(in: AppDelegate.shared.main)
                            }
                            if ok { Button(T("Se déconnecter")) { OpenRouter.signOut(); openRouterSigned = false } }
                            Spacer()
                        }
                        Picker(T("Modèle"), selection: bind(\.aiOpenRouterModel)) {
                            ForEach(OpenRouter.models, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        Text(T("Tu te connectes sur openrouter.ai avec ton compte (Google, GitHub ou e-mail) : pas de clé à copier. Tu as ainsi Claude, Gemini ou GPT, payés sur tes crédits OpenRouter, avec un plafond que tu règles sur openrouter.ai."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .onAppear { openRouterSigned = OpenRouter.hasKey }
                } else if store.state.settings.aiProvider == "local" {
                    Section(title: T("Modèle sur ce Mac"), icon: "desktopcomputer") {
                        Picker(T("Application"), selection: bind(\.aiLocalApp)) {
                            ForEach(LocalAI.App.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                        }.pickerStyle(.segmented)
                        let app = LocalAI.App(rawValue: store.state.settings.aiLocalApp) ?? .ollama
                        if let list = localModels, !list.isEmpty {
                            Picker(T("Modèle"), selection: bind(\.aiLocalModel)) {
                                Text(T("Le premier installé")).tag("")
                                ForEach(list, id: \.self) { Text($0).tag($0) }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                                Text(localModels == nil ? T("Recherche…") : T("{0} ne répond pas, ou n’a aucun modèle installé.", app.name)).font(.system(size: 13, weight: .medium))
                            }
                            HStack {
                                Button(T("Télécharger {0}…", app.name)) { NSWorkspace.shared.open(app.site) }
                                Button(T("Vérifier à nouveau")) { Task { localModels = await LocalAI.models(app) } }
                                Spacer()
                            }
                        }
                        Text(T("Gratuit et sans compte : le modèle tourne sur ton Mac et rien ne le quitte. Les réponses sont plus lentes et moins fines qu’avec Claude."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .task(id: store.state.settings.aiLocalApp) { localModels = nil; localModels = await LocalAI.models(LocalAI.App(rawValue: store.state.settings.aiLocalApp) ?? .ollama) }
                } else {
                    Section(title: T("Compte Claude (API)"), icon: "key") {
                        HStack(spacing: 8) {
                            Image(systemName: AI.shared.hasKey ? "checkmark.seal.fill" : "exclamationmark.circle").foregroundStyle(AI.shared.hasKey ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                            Text(AI.shared.hasKey ? T("Connecté — clé gardée dans le trousseau") : T("Pas encore connecté")).font(.system(size: 13, weight: .medium))
                        }
                        HStack {
                            SecureField(AI.shared.hasKey ? T("Coller une autre clé pour la remplacer") : "sk-ant-…", text: $aiKey)
                            Button(T("Enregistrer")) { AI.shared.setKey(aiKey); aiKey = "" }.disabled(aiKey.count < 20)
                        }
                        HStack {
                            Button(T("Créer une clé sur la console Anthropic…")) { NSWorkspace.shared.open(URL(string: "https://console.anthropic.com/settings/keys")!) }
                            Spacer()
                        }
                        Text(T("Anthropic n’autorise pas les applications tierces à utiliser un abonnement Claude Pro ou Max : l’IA de Héon passe donc par une clé de l’API Claude, facturée à l’usage.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
        case .appearance:
                AppearancePane()
        case .passwords:
                Section(title: T("Mots de passe"), icon: "key") {
                    Text(T("{0} mots de passe enregistrés, chiffrés avec le trousseau macOS. Touch ID est demandé pour les afficher ou les copier.", Passwords.shared.entries.count)).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(T("Ouvrir les mots de passe… (⌥⌘P)")) { AppDelegate.shared.openPasswords() }
                        Button(T("Adresses et cartes…")) { Panels.show(.autofill) }
                        Spacer()
                    }
                    Text(T("Tu y retrouves aussi l’import (Mots de passe d’Apple, Chrome, Firefox, Bitwarden, 1Password) et l’export. Sur un site, le menu des identifiants propose « Gérer les mots de passe… ».")).font(.caption).foregroundStyle(.secondary)
                }
                Section(title: T("Adresses e-mail privées"), icon: "envelope.badge.shield.half.filled") {
                    DuckAliasSection()
                }
        case .screenTime:
                ScreenTimePane()
        case .labs:
                LabsPane()
        case .data:
                Section(title: T("Données"), icon: "externaldrive") {
                    HStack {
                        Button(T("Importer depuis Arc…")) { AppDelegate.shared.importArc() }
                        Button(T("Importer depuis un autre navigateur…")) { AppDelegate.shared.importBrowser() }
                    }
                    HStack {
                        Button(T("Raccourcis clavier…")) { Panels.show(.shortcuts) }
                        Button(T("Effacer les données de navigation…")) { Panels.show(.clearData) }
                    }
                    Text(T("Version {0} · dossier des données : {1}", appVersion(), Paths.data.path)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
        }
    }

    func providerHint(_ p: String) -> String {
        switch p {
        case "openrouter": return T("Ton compte OpenRouter : Claude et d’autres modèles, sans clé à coller.")
        case "local": return T("Un modèle sur ton Mac avec Ollama ou LM Studio : gratuit, rien ne sort.")
        case "codex": return T("Ton abonnement ChatGPT, via l’outil Codex d’OpenAI.")
        default: return T("Une clé de l’API Claude, facturée à l’usage.")
        }
    }
    func codexLabel(_ s: String) -> String {
        if s.localizedCaseInsensitiveContains("chatgpt") { return T("Connecté avec ton compte ChatGPT") }
        if s.localizedCaseInsensitiveContains("api key") { return T("Connecté avec une clé API OpenAI (facturée à l’usage)") }
        if s.localizedCaseInsensitiveContains("not logged") { return T("Pas encore connecté") }
        return s
    }
    func bind<T>(_ kp: WritableKeyPath<HeonCore.Settings, T>) -> Binding<T> {
        Binding(get: { store.state.settings[keyPath: kp] }, set: { v in store.mutate { $0.settings[keyPath: kp] = v } })
    }
    func saveKeepAlive() {
        let list = keepAliveText.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map { URLs.hostOf(String($0).contains("://") ? String($0) : "https://" + $0) }.filter { !$0.isEmpty }
        store.mutate { $0.settings.keepAlive = list }
    }
    func addRule() {
        guard let host = AppDelegate.prompt(T("Site (ex. github.com)"), value: ""), !host.isEmpty else { return }
        let h = URLs.hostOf(host.contains("://") ? host : "https://" + host)
        let spaces = store.state.spaces.filter { !$0.isPrivate }
        let a = NSAlert()
        a.messageText = T("Ouvrir {0} dans quel espace ?", h)
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        spaces.forEach { pop.addItem(withTitle: ($0.emoji.isEmpty ? "" : $0.emoji + " ") + $0.name) }
        a.accessoryView = pop
        a.addButton(withTitle: "OK"); a.addButton(withTitle: T("Annuler"))
        guard a.runModal() == .alertFirstButtonReturn, pop.indexOfSelectedItem >= 0 else { return }
        store.mutate { $0.settings.linkRules.append(LinkRule(host: h, spaceId: spaces[pop.indexOfSelectedItem].id)) }
    }
}

enum Relaunch {
    static func now() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Addons et sécurité
struct AddonsView: View {
    @Environment(Store.self) var store
    @State private var tick = 0
    var body: some View {
        let blocker = Blocker.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Section(title: T("Addons"), icon: "puzzlepiece.extension") {
                    toggle("adblock", T("Bloqueur de pubs, traqueurs et bandeaux de cookies"), T("Dans le moteur (WebKit) : rapide, aucun script dans les pages. Clic droit sur une page pour le couper sur un site."))
                    toggle("videoSpeed", T("Vitesse des vidéos"), T("Pastille au survol d’une vidéo ; S plus lent, D plus rapide, R 1× ↔ dernière vitesse. Mémorisée par site."))
                    toggle("ytAddons", "SponsorBlock", T("YouTube : saute les passages sponsorisés, autopromos et rappels d’abonnement (segments signalés par la communauté SponsorBlock). Bouton « Revoir » pour revenir en arrière."))
                    toggle("ytIntro", T("YouTube : sauter les intros et génériques"), T("Avec SponsorBlock : les intros, génériques et écrans de fin signalés par la communauté sont passés (bouton « Revoir »)."))
                    toggle("pdfReader", T("Lecteur PDF de Héon"), T("Les PDF s’ouvrent dans le lecteur de Héon : miniatures, recherche, surlignage, soulignement, notes. Tes annotations sont gardées sur ce Mac (pas en navigation privée)."))
                    VStack(alignment: .leading, spacing: 2) {
                        Picker(T("Quand tu quittes un onglet qui joue une vidéo"), selection: Binding(get: { AutoPip.mode }, set: { AutoPip.mode = $0; tick += 1 })) {
                            Text(T("Image dans l’image")).tag("pip")
                            Text(T("Mini-lecteur dans la barre latérale")).tag("sidebar")
                            Text(T("Rien")).tag("off")
                        }
                        Text(T("La vidéo continue pendant que tu fais autre chose (pas pour les appels visio).")).font(.caption).foregroundStyle(.secondary)
                    }
                    toggle("pipButton", T("Bouton « Image dans l’image »"), T("Au survol d’une vidéo, sur tous les sites (même ceux qui l’ont désactivée)."))
                    toggle("popupGuard", T("Bloquer les onglets de pub"), T("Les lecteurs vidéo (streaming…) et régies qui ouvrent un onglet de pub à chaque clic : l’onglet n’est pas ouvert (message avec « Ouvrir » au cas où). Les connexions Google, Apple, PayPal… restent permises."))
                }
                let added = Catalog.all.filter { store.addons.state($0.id) != .available }
                Section(title: T("Mes extensions"), icon: "square.stack.3d.up") {
                    if added.isEmpty { Text(T("Aucune pour l’instant : ajoute celles qui te servent depuis le catalogue ci-dessous.")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(added) { m in ModuleCard(module: m, state: store.addons.state(m.id)) { st in setModule(m.id, st) } }
                }
                Section(title: T("Catalogue"), icon: "square.grid.2x2") {
                    Text(T("Extensions facultatives : rien ne tourne dans les pages tant qu’elles ne sont pas ajoutées.")).font(.caption).foregroundStyle(.secondary)
                    ForEach(Catalog.all.filter { store.addons.state($0.id) == .available }) { m in
                        ModuleCard(module: m, state: .available) { st in setModule(m.id, st) }
                    }
                }
                UserModulesSection()
                Section(title: T("Listes du bloqueur"), icon: "shield.lefthalf.filled") {
                    Text(T("Téléchargées depuis leurs sources officielles, mises à jour tous les 3 jours.")).font(.caption).foregroundStyle(.secondary)
                    ForEach(["generic", "privacy", "cookies", "regional"], id: \.self) { kind in
                        Text(kindLabel(kind)).font(.subheadline.weight(.semibold)).padding(.top, 4)
                        ForEach(BlockLists.all.filter { $0.kind == kind }) { l in
                            HStack {
                                Toggle(l.name, isOn: Binding(get: { blocker.selected.contains(l.id) }, set: { on in
                                    var s = blocker.selected
                                    if on { s.append(l.id) } else { s.removeAll { $0 == l.id } }
                                    blocker.setLists(s); tick += 1
                                }))
                                Spacer()
                                Text(blocker.status[l.id] ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Button(T("Mettre à jour maintenant")) { blocker.refresh(force: true) }.disabled(blocker.busy)
                        if blocker.busy { ProgressView().controlSize(.small) }
                    }
                    if !store.addons.adblockAllow.isEmpty {
                        Text(T("Coupé sur : {0}", store.addons.adblockAllow.joined(separator: ", "))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section(title: T("Sécurité"), icon: "lock.shield") {
                    toggle("httpsOnly", T("HTTPS uniquement"), T("Les sites sont ouverts en HTTPS ; s’ils ne le proposent pas, Héon prévient avant de continuer en http."))
                    toggle("cleanLinks", T("Liens nettoyés"), T("Les paramètres de pistage (utm_…, fbclid, gclid…) sont retirés des adresses."))
                    toggle("phishing", T("Anti-hameçonnage et malware"), T("Protection de WebKit + listes phishing-filter et URLhaus (mises à jour tous les 2 jours)."))
                    Text(T("Toujours actifs : bac à sable de WebKit pour chaque page, permissions demandées site par site (jamais en http), téléchargements mis en quarantaine macOS, mots de passe chiffrés dans le trousseau.")).font(.caption).foregroundStyle(.secondary)
                }
                Section(title: T("Mode sombre des sites"), icon: "moon") {
                    Toggle(T("Mode sombre pour tous les sites"), isOn: Binding(get: { store.addons.darkAll }, set: { _ in AppDelegate.shared.toggleDarkAll(); tick += 1 }))
                    let sites = store.addons.darkSites.sorted { $0.key < $1.key }
                    ForEach(sites, id: \.key) { k, v in
                        HStack { Text(k); Spacer(); Text(v ? T("sombre") : T("normal")).foregroundStyle(.secondary)
                            Button { store.addons.darkSites[k] = nil; WebEngine.shared.addonsChanged(); tick += 1 } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain) }
                    }
                }
                Section(title: T("Boosts"), icon: "paintbrush") {
                    let boosts = store.addons.boosts.keys.sorted()
                    if boosts.isEmpty { Text(T("Clic droit sur une page › « Booster ce site… » pour ajouter ton CSS / JS.")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(boosts, id: \.self) { h in
                        HStack { Text(h); Spacer(); Button(T("Modifier…")) { AppDelegate.shared.editBoost(h) } }
                    }
                }
            }
            .padding(18)
            .id(tick)
        }
    }
    /// Ajouter / mettre en pause / retirer un module du catalogue, sans redémarrer (les pages reçoivent la nouvelle config).
    func setModule(_ id: String, _ st: ModuleState) {
        if id == "languageTool" {
            // envoie le texte tapé à un service externe : confirmation avant la première activation
            if st == .active && store.addons.languageToolConsent != "yes" && !LanguageToolConsent.confirm() { return }
            LanguageToolConsent.apply(st)
        } else {
            store.addons.setState(id, st)
            WebEngine.shared.addonsChanged()
        }
        tick += 1
    }
    func kindLabel(_ k: String) -> String {
        switch k { case "generic": return T("Publicités"); case "privacy": return T("Traqueurs et réseaux sociaux"); case "cookies": return T("Bandeaux de cookies et fenêtres surgissantes"); default: return T("Listes régionales") }
    }
    func toggle(_ key: String, _ title: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: Binding(get: { store.addons.on(key) }, set: { v in
                store.addons.enabled[key] = v
                WebEngine.shared.addonsChanged()
                if key == "adblock" { Blocker.shared.reapply() }
                tick += 1
            }))
            Text(help).font(.caption).foregroundStyle(.secondary).padding(.trailing, 56)
        }
    }
}

// MARK: - Mots de passe
struct PasswordsView: View {
    @State private var query = ""
    @State private var revealed: [String: String] = [:]
    @State private var tick = 0
    @State private var editing: PasswordForm?
    @State private var checking = false
    @State private var onlyProblems = false
    struct PasswordForm: Identifiable { var id: String; var oldId: String?; var site = "", username = "", password = "" }
    var body: some View {
        let pw = Passwords.shared
        let list = pw.entries.filter { query.isEmpty || $0.origin.localizedCaseInsensitiveContains(query) || $0.username.localizedCaseInsensitiveContains(query) }
            .filter { !onlyProblems || !PasswordCheck.problems($0).isEmpty }
            .sorted { $0.origin < $1.origin }
        let sum = PasswordCheck.summary
        VStack(spacing: 0) {
            HStack {
                TextField(T("Rechercher"), text: $query).textFieldStyle(.roundedBorder)
                Button { editing = PasswordForm(id: "new") } label: { Label(T("Ajouter"), systemImage: "plus") }
                Menu(T("Importer / exporter")) {
                    Button(T("Importer un fichier CSV (Mots de passe d’Apple, Chrome, Firefox, Bitwarden, 1Password)…")) { importCSV() }
                    Button(T("Exporter pour l’app Mots de passe d’Apple…")) { exportCSV() }
                }.fixedSize()
            }.padding(12)
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key").foregroundStyle(.secondary)
                Text(T("Passkeys")).fontWeight(.medium)
                Text(Passkeys.label).foregroundStyle(.secondary).font(.caption).lineLimit(2)
                Spacer()
                if Passkeys.supported && Passkeys.state != .authorized {
                    Button(T("Autoriser…")) { Passkeys.request { _ in tick += 1 } }
                }
            }
            .id(tick)
            .padding(.horizontal, 12).padding(.bottom, 8)
            // contrôle de sécurité : fuités (Have I Been Pwned, sans envoyer le mot de passe), réutilisés, faibles
            HStack(spacing: 8) {
                let bad = sum.pwned + sum.reused + sum.weak
                Image(systemName: PasswordCheck.db.checkedAt == 0 ? "shield" : bad == 0 ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(PasswordCheck.db.checkedAt == 0 ? AnyShapeStyle(.secondary) : bad == 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                VStack(alignment: .leading, spacing: 1) {
                    Text(T("Contrôle de sécurité")).fontWeight(.medium)
                    Text(PasswordCheck.db.checkedAt == 0 ? T("Jamais lancé : vérifie si tes mots de passe ont fuité, sont réutilisés ou trop simples.")
                         : bad == 0 ? T("Aucun problème trouvé · vérifié le {0}", Date(timeIntervalSince1970: PasswordCheck.db.checkedAt / 1000).formatted(date: .abbreviated, time: .shortened))
                         : T("{0} fuité(s) · {1} réutilisé(s) · {2} faible(s)", sum.pwned, sum.reused, sum.weak))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if bad > 0 { Toggle(T("Problèmes seulement"), isOn: $onlyProblems).toggleStyle(.checkbox).font(.caption) }
                if checking { ProgressView().controlSize(.small) }
                Button(T("Vérifier")) {
                    checking = true
                    Task { @MainActor in
                        let n = await PasswordCheck.runAll()
                        checking = false; tick += 1
                        if n == nil { let a = NSAlert(); a.messageText = T("Vérification incomplète"); a.informativeText = T("Le service Have I Been Pwned ne répond pas. Réessaie plus tard."); a.runModal() }
                    }
                }.disabled(checking || pw.entries.isEmpty)
                .help(T("Seuls les 5 premiers caractères de l’empreinte de chaque mot de passe sont envoyés : ni le mot de passe, ni son empreinte complète ne quittent ton Mac."))
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            List {
                ForEach(list, id: \.id) { e in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(URLComponents(string: e.origin)?.host ?? e.origin).font(.headline)
                            Text(e.username.isEmpty ? T("(sans identifiant)") : e.username).foregroundStyle(.secondary)
                            let probs = PasswordCheck.problems(e)
                            if !probs.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(probs, id: \.self) { p in
                                        Text(p).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Capsule().fill((p == T("Fuité") ? Color.red : Color.orange).opacity(0.18)))
                                            .foregroundStyle(p == T("Fuité") ? Color.red : Color.orange)
                                    }
                                }
                            }
                        }
                        Spacer()
                        if let r = revealed[e.id] { Text(r).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
                        Button(revealed[e.id] == nil ? T("Afficher") : T("Masquer")) {
                            if revealed[e.id] != nil { revealed[e.id] = nil; return }
                            pw.unlock(T("afficher un mot de passe")) { ok in if ok { revealed[e.id] = pw.password(of: e) ?? "?" } }
                        }
                        Button(T("Copier")) {
                            pw.unlock(T("copier un mot de passe")) { ok in
                                guard ok, let p = pw.password(of: e) else { return }
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p, forType: .string)
                                // effacé du presse-papiers 60 s plus tard s'il y est toujours
                                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if NSPasteboard.general.string(forType: .string) == p { NSPasteboard.general.clearContents() } }
                            }
                        }
                        Button(T("Modifier")) {
                            pw.unlock(T("modifier un mot de passe")) { ok in
                                guard ok else { return }
                                editing = PasswordForm(id: e.id, oldId: e.id, site: e.origin, username: e.username, password: pw.password(of: e) ?? "")
                            }
                        }
                        Button { if let u = URL(string: e.origin) { AppDelegate.shared.main.open(u.absoluteString) } } label: { Image(systemName: "arrow.up.forward.square") }
                            .buttonStyle(.borderless).help(T("Ouvrir le site"))
                        Button(role: .destructive) { pw.delete(e.id); tick += 1 } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
                if !pw.never.isEmpty {
                    Text(T("Jamais proposé pour :")).font(.caption).foregroundStyle(.secondary)
                    ForEach(pw.never, id: \.self) { o in HStack { Text(o); Spacer(); Button(T("Retirer")) { pw.forgetNever(o); tick += 1 } } }
                }
            }
            .id(tick)
            Text(T("{0} mots de passe · chiffrés avec le trousseau macOS · Touch ID pour les afficher", pw.entries.count)).font(.caption).foregroundStyle(.secondary).padding(8)
        }
        .sheet(item: $editing) { f in
            PasswordEditor(form: f) { site, user, pass in
                if let old = f.oldId { pw.delete(old) }
                pw.upsert(origin: site, username: user, password: pass)
                if let e = pw.entries.first(where: { $0.origin == site && $0.username == user }) { PasswordCheck.checkSaved(id: e.id) }
                editing = nil; revealed = [:]; tick += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { tick += 1 }
            } cancel: { editing = nil }
        }
    }
    func importCSV() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.directoryURL = Paths.downloads
        p.message = T("Depuis l’app Mots de passe : Fichier › Exporter tous les mots de passe…, puis choisis le fichier ici.")
        guard p.runModal() == .OK, let u = p.url, let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        let r = Passwords.shared.importCSV(text)
        tick += 1
        // mots de passe importés : contrôle de sécurité dans la foulée
        checking = true
        Task { @MainActor in _ = await PasswordCheck.runAll(); checking = false; tick += 1 }
        PlainFile.offerTrash(u, lead: T("{0} ajoutés, {1} mis à jour depuis « {2} ».", r.added, r.updated, u.lastPathComponent), steps: [])
    }
    func exportCSV() {
        Passwords.shared.unlock(T("exporter les mots de passe")) { ok in
            guard ok else { return }
            let s = NSSavePanel()
            s.nameFieldStringValue = "Heon-mots-de-passe.csv"
            s.directoryURL = Paths.downloads
            s.allowedContentTypes = [.commaSeparatedText]
            guard s.runModal() == .OK, let u = s.url else { return }
            let csv = Passwords.shared.exportCSV()
            do { try csv.write(to: u, atomically: true, encoding: .utf8) } catch {
                let a = NSAlert(); a.messageText = T("Export impossible"); a.informativeText = error.localizedDescription; a.runModal(); return
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
            let n = max(0, csv.split(separator: "\n").count - 1)
            PlainFile.offerTrash(u, lead: T("{0} mots de passe exportés dans « {1} ».", n, u.lastPathComponent), steps: [
                T("1. Ouvre l’app Mots de passe (bouton ci-dessous)."),
                T("2. Dans la barre des menus : Fichier › Importer des mots de passe…, puis choisis ce fichier. Ils arrivent sur ton iPhone via iCloud."),
                T("3. Une fois l’import terminé, mets le fichier à la corbeille."),
            ])
        }
    }
}

/// Ajouter / modifier un identifiant à la main.
struct PasswordEditor: View {
    let form: PasswordsView.PasswordForm
    let save: (String, String, String) -> Void
    let cancel: () -> Void
    @State private var site = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var show = false
    private var origin: String? {
        var t = site.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard let u = URLComponents(string: t), let h = u.host, h.contains(".") || h == "localhost" else { return nil }
        return "\(u.scheme ?? "https")://\(h)" + (u.port.map { ":\($0)" } ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(form.oldId == nil ? T("Nouveau mot de passe") : T("Modifier le mot de passe")).font(.headline)
            TextField(T("Site (ex. exemple.fr)"), text: $site).textFieldStyle(.roundedBorder)
            TextField(T("Identifiant ou e-mail"), text: $user).textFieldStyle(.roundedBorder)
            HStack {
                if show { TextField(T("Mot de passe"), text: $pass).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)) }
                else { SecureField(T("Mot de passe"), text: $pass).textFieldStyle(.roundedBorder) }
                Button { show.toggle() } label: { Image(systemName: show ? "eye.slash" : "eye") }.buttonStyle(.borderless)
                Button(T("Générer")) { pass = strongPassword(); show = true }
            }
            HStack {
                Spacer()
                Button(T("Annuler"), action: cancel).keyboardShortcut(.cancelAction)
                Button(T("Enregistrer")) { if let o = origin { save(o, user.trimmingCharacters(in: .whitespaces), pass) } }
                    .keyboardShortcut(.defaultAction).disabled(origin == nil || pass.isEmpty)
            }
        }
        .padding(20).frame(width: 420)
        .onAppear { site = form.site; user = form.username; pass = form.password }
    }
}

/// Fichier CSV de mots de passe en clair : on propose de le supprimer.
enum PlainFile {
    static let applePasswords = URL(fileURLWithPath: "/System/Applications/Passwords.app")
    static func offerTrash(_ u: URL, lead: String, steps: [String]) {
        let a = NSAlert()
        a.messageText = T("Fichier en clair")
        a.informativeText = ([lead] + steps + ["", T("Ce fichier CSV contient tes mots de passe sans chiffrement : n’importe quelle app ou personne qui y a accès peut les lire. Supprime-le dès que tu n’en as plus besoin.")]).joined(separator: "\n")
        a.addButton(withTitle: T("Mettre à la corbeille"))
        a.addButton(withTitle: T("Garder le fichier"))
        a.addButton(withTitle: T("Afficher dans le Finder"))
        let canOpen = FileManager.default.fileExists(atPath: applePasswords.path)
        if canOpen { a.addButton(withTitle: T("Ouvrir Mots de passe")) }
        switch a.runModal() {
        case .alertFirstButtonReturn:
            let ok = (try? FileManager.default.trashItem(at: u, resultingItemURL: nil)) != nil
            AppDelegate.shared.focused?.model.show(ok ? T("Fichier mis à la corbeille — pense à la vider") : T("Impossible de supprimer le fichier"), seconds: 4.5)
        case .alertThirdButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([u])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { offerTrash(u, lead: lead, steps: steps) }
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
            NSWorkspace.shared.open(applePasswords)
            // revient après l'import pour proposer la corbeille
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { offerTrash(u, lead: lead, steps: steps) }
        default: break
        }
    }
}

// MARK: - Téléchargements
struct DownloadsView: View {
    var body: some View {
        let d = Downloads.shared
        VStack(spacing: 0) {
            List(d.items) { it in DownloadRow(item: it) }
            HStack {
                Button(T("Ouvrir le dossier Téléchargements")) { NSWorkspace.shared.open(Paths.downloads) }
                Spacer()
                Button(T("Effacer la liste")) { d.clear() }
            }.padding(10)
        }
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path.isEmpty ? "/tmp" : item.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name.nilIfEmpty ?? T("Téléchargement…")).lineLimit(1)
                if item.state == "progressing" {
                    ProgressView(value: item.total > 0 ? Double(item.received) / Double(item.total) : 0).controlSize(.small)
                    Text("\(ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file)) / \(item.total > 0 ? ByteCountFormatter.string(fromByteCount: item.total, countStyle: .file) : "?")")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(item.state == "completed" ? ByteCountFormatter.string(fromByteCount: item.total, countStyle: .file) + " · " + URLs.hostOf(item.url) : item.state == "cancelled" ? T("Annulé") : T("Interrompu"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if item.state == "progressing" { Button(T("Pause")) { Downloads.shared.cancel(item) } }
            if item.state == "interrupted", item.resumeData != nil { Button(T("Reprendre")) { Downloads.shared.resume(item, using: AppDelegate.shared.focused?.activeWebView ?? WebEngine.shared.views.values.first) } }
            if item.state == "completed" {
                Button { Downloads.shared.open(item, window: nil) } label: { Image(systemName: "arrow.up.forward.app") }.buttonStyle(.borderless).help(T("Ouvrir"))
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help(T("Afficher dans le Finder"))
            }
        }
        .padding(.vertical, 3)
        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: item.path)) ?? NSItemProvider() }
    }
}

// MARK: - Bibliothèque : archive, historique, captures, téléchargements (idée d'Arc : un seul endroit)
struct LibraryView: View {
    @Environment(Store.self) var store
    @State private var tab = 0
    @State private var query = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text(T("Archive")).tag(0); Text(T("Historique")).tag(1); Text(T("Captures")).tag(2); Text(T("Téléchargements")).tag(3)
                    Text(T("À lire")).tag(4)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 500)
                Spacer()
                TextField(T("Rechercher"), text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
            }.padding(12)
            switch tab {
            case 0:
                List(store.state.archive.filter { query.isEmpty || ($0.title + $0.url).localizedCaseInsensitiveContains(query) }, id: \.self) { a in
                    LibRow(title: a.title, url: a.url, favicon: a.favicon, detail: "\(a.space) · " + Date(timeIntervalSince1970: a.archivedAt / 1000).formatted(.relative(presentation: .named).locale(I18n.locale)))
                        .contextMenu { Button(T("Supprimer de l’archive")) { store.mutate { s in s.archive.removeAll { $0 == a } } } }
                }
            case 1:
                List(store.history.filter { query.isEmpty || ($0.title + $0.url).localizedCaseInsensitiveContains(query) }.prefix(600), id: \.url) { h in
                    LibRow(title: h.title, url: h.url, favicon: h.favicon, detail: T("{0} visites", h.visits) + " · " + Date(timeIntervalSince1970: h.last / 1000).formatted(.relative(presentation: .named).locale(I18n.locale)))
                }
            case 2: CapturesGrid(query: query)
            case 4: ReadingListView(query: query)
            default: DownloadsView()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .heonLibraryTab)) { n in if let t = n.object as? Int { tab = t } }
    }
}

struct LibRow: View {
    let title: String, url: String, favicon: String, detail: String
    var body: some View {
        HStack(spacing: 10) {
            URLFavicon(url: favicon.isEmpty ? URLs.faviconFor(url) : favicon)
            VStack(alignment: .leading) {
                Text(title.nilIfEmpty ?? url).lineLimit(1)
                Text(URLs.hostOf(url) + " · " + detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { AppDelegate.shared.main.open(url); AppDelegate.shared.main.window?.makeKeyAndOrderFront(nil) }
        .help(T("Double-clic pour rouvrir"))
    }
}

struct CapturesGrid: View {
    let query: String
    @State private var files: [URL] = []
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                ForEach(files.filter { query.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(query) }, id: \.self) { f in
                    VStack {
                        if let img = NSImage(contentsOf: f) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 6)) }
                        Text(f.deletingPathExtension().lastPathComponent).font(.caption).lineLimit(1)
                    }
                    .onTapGesture(count: 2) { NSWorkspace.shared.open(f) }
                    .onDrag { NSItemProvider(contentsOf: f) ?? NSItemProvider() }
                    .contextMenu {
                        Button(T("Afficher dans le Finder")) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                        Button(T("Copier")) { if let i = NSImage(contentsOf: f) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([i]) } }
                        Button(T("Mettre à la corbeille")) { try? FileManager.default.trashItem(at: f, resultingItemURL: nil); load() }
                    }
                }
            }.padding(12)
            if files.isEmpty { Text(T("Tes captures d’écran (⇧⌘2) arrivent ici.")).foregroundStyle(.secondary).padding(40) }
        }
        .onAppear(perform: load)
    }
    func load() {
        files = ((try? FileManager.default.contentsOfDirectory(at: Paths.captures, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "png" }
            .sorted { (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast) ?? .distantPast > (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast) ?? .distantPast }
    }
}

// MARK: - Raccourcis clavier
struct ShortcutsView: View {
    @State private var recording: String?
    @State private var tick = 0
    @State private var monitor: Any?
    @State private var message = ""
    var body: some View {
        let list = AppDelegate.shared.shortcuts.list
        VStack(spacing: 0) {
            List {
                ForEach(Array(Dictionary(grouping: list, by: \.menu).sorted { a, b in list.firstIndex { $0.menu == a.key }! < list.firstIndex { $0.menu == b.key }! }), id: \.key) { menu, items in
                    SwiftUI.Section(menu) {
                        ForEach(items) { e in
                            HStack {
                                Text(e.label)
                                Spacer()
                                Button(recording == e.cmd ? T("Tape le raccourci…") : (e.now.isEmpty ? T("Aucun") : Accel.parse(e.now)?.label ?? e.now)) { record(e.cmd) }
                                    .frame(minWidth: 120)
                                if e.now != e.def {
                                    Button { set(e.cmd, nil) } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.borderless).help(T("Par défaut : {0}", Accel.parse(e.def)?.label ?? T("aucun")))
                                }
                                Button { set(e.cmd, "") } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless).help(T("Retirer le raccourci"))
                            }
                        }
                    }
                }
            }
            .id(tick)
            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(T("Tout remettre par défaut")) { AppDelegate.shared.shortcuts.reset(); AppDelegate.shared.buildMenu(); tick += 1 }
            }.padding(10)
        }
        .onDisappear { stop() }
    }
    func record(_ cmd: String) {
        stop()
        recording = cmd
        Panels.escapeCloses = false
        // les raccourcis du menu sont coupés pendant l'enregistrement
        let saved = NSApp.mainMenu
        NSApp.mainMenu = NSMenu()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); NSApp.mainMenu = saved; return nil }
            guard let a = Shortcuts.accel(from: e) else { return nil }
            stop()
            NSApp.mainMenu = saved
            set(cmd, a)
            return nil
        }
    }
    func stop() { if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil; recording = nil; DispatchQueue.main.async { Panels.escapeCloses = true } }
    func set(_ cmd: String, _ a: String?) {
        let freed = AppDelegate.shared.shortcuts.set(cmd, a)
        AppDelegate.shared.buildMenu()
        message = freed.isEmpty ? "" : T("Retiré de : {0}", freed.joined(separator: ", "))
        tick += 1
    }
}

// MARK: - Effacer les données de navigation
struct ClearDataView: View {
    @State private var range = 3600.0
    @State private var history = true
    @State private var cookies = false
    @State private var cache = true
    @State private var done = ""
    var body: some View {
        Form {
            Picker(T("Période"), selection: $range) {
                Text(T("Dernière heure")).tag(3600.0); Text(T("Dernières 24 heures")).tag(86400.0); Text(T("7 derniers jours")).tag(604800.0)
                Text(T("4 dernières semaines")).tag(2419200.0); Text(T("Depuis toujours")).tag(0.0)
            }
            Toggle(T("Historique et archive"), isOn: $history)
            Toggle(T("Cookies et données des sites"), isOn: $cookies)
            Text(T("Connexions, préférences et stockage des sites : tu seras déconnecté.")).font(.caption).foregroundStyle(.secondary)
            Toggle(T("Fichiers en cache"), isOn: $cache)
            HStack {
                Text(done).foregroundStyle(.secondary)
                Spacer()
                Button(T("Effacer")) { clear() }.buttonStyle(.borderedProminent).disabled(!(history || cookies || cache))
            }
        }
        .formStyle(.grouped)
    }
    func clear() {
        let since = range == 0 ? Date.distantPast : Date().addingTimeInterval(-range)
        if history { Store.shared.clearHistory(since: range == 0 ? 0 : since.timeIntervalSince1970 * 1000) }
        var types = Set<String>()
        if cookies { types.formUnion(WKWebsiteDataStore.allWebsiteDataTypes().subtracting([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache])) }
        if cache { types.formUnion([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]) }
        let stores = [Profiles.dataStore] + Store.shared.state.spaces.filter(\.isolated).map { WKWebsiteDataStore(forIdentifier: stableUUID("heon-space-" + $0.id)) }
        let g = DispatchGroup()
        for s in stores where !types.isEmpty { g.enter(); s.removeData(ofTypes: types, modifiedSince: since) { g.leave() } }
        g.notify(queue: .main) { done = T("C’est effacé.") }
    }
}

// MARK: - Modifier l'espace (nom, emoji, couleur, apparence, profil)
struct SpaceEditor: View {
    @Environment(Store.self) var store
    let spaceId: String
    var body: some View {
        if let sp = store.space(spaceId) {
            Form {
                TextField(T("Nom"), text: Binding(get: { sp.name }, set: { v in store.updateSpace(spaceId) { $0.name = v } }))
                TextField(T("Emoji"), text: Binding(get: { sp.emoji }, set: { v in store.updateSpace(spaceId) { $0.emoji = String(v.prefix(2)) } }))
                    .help(T("⌃⌘Espace pour choisir un emoji"))
                SwiftUI.Section(T("Couleur")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 7)) {
                        ForEach(Palette.colors, id: \.hex) { c in
                            Circle().fill(Color(nsColor: NSColor(hex: c.hex))).frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(Color.primary, lineWidth: sp.color == c.hex ? 2 : 0))
                                .onTapGesture { store.updateSpace(spaceId) { $0.color = c.hex } }.help(c.name)
                        }
                    }
                    ColorPicker(T("Autre couleur"), selection: Binding(get: { Color(nsColor: NSColor(hex: sp.color)) }, set: { c in store.updateSpace(spaceId) { $0.color = NSColor(c).hexString } }), supportsOpacity: false)
                }
                SwiftUI.Section(T("Apparence")) {
                    Picker(T("Remplissage"), selection: Binding(get: { sp.look.grad.isEmpty ? 0 : (sp.look.anim ? 2 : 1) }, set: { v in
                        store.updateSpace(spaceId) { s in
                            if v == 0 { s.look.grad = ""; s.look.anim = false }
                            else { if s.look.grad.isEmpty { s.look.grad = Palette.colors[(Palette.colors.firstIndex { $0.hex == s.color } ?? 0 + 3) % Palette.colors.count].hex }; s.look.anim = v == 2 }
                        }
                    })) { Text(T("Uni")).tag(0); Text(T("Dégradé")).tag(1); Text(T("Dégradé animé")).tag(2) }.pickerStyle(.segmented)
                    if !sp.look.grad.isEmpty {
                        ColorPicker(T("2e couleur du dégradé"), selection: Binding(get: { Color(nsColor: NSColor(hex: sp.look.grad)) }, set: { c in store.updateSpace(spaceId) { $0.look.grad = NSColor(c).hexString } }), supportsOpacity: false)
                    }
                    Slider(value: Binding(get: { sp.look.tint }, set: { v in store.updateSpace(spaceId) { $0.look.tint = v } }), in: 0.3...1) { Text(T("Intensité")) }
                    Picker(T("Texte"), selection: Binding(get: { sp.look.theme }, set: { v in store.updateSpace(spaceId) { $0.look.theme = v } })) {
                        Text(T("Auto (couleur)")).tag("auto"); Text(T("Clair")).tag("light"); Text(T("Sombre")).tag("dark"); Text(T("Comme macOS")).tag("system")
                    }
                    HStack {
                        Text(T("Fond d’écran"))
                        Spacer()
                        if sp.look.bg != nil { Button(T("Retirer")) { store.updateSpace(spaceId) { $0.look.bg = nil } } }
                        Button(T("Choisir une image, un GIF ou une vidéo…")) { pickBackground() }
                    }
                    if let bg = sp.look.bg {
                        Slider(value: Binding(get: { bg.blur }, set: { v in store.updateSpace(spaceId) { $0.look.bg?.blur = v } }), in: 0...40) { Text(T("Flou")) }
                        Slider(value: Binding(get: { bg.dim }, set: { v in store.updateSpace(spaceId) { $0.look.bg?.dim = v } }), in: 0...0.8) { Text(T("Assombrir")) }
                    }
                }
                SpaceThemeSection(spaceId: spaceId)
                SwiftUI.Section(T("Profil")) {
                    Toggle(T("Profil séparé (cookies, comptes et cache propres à cet espace)"), isOn: Binding(get: { sp.isolated }, set: { v in
                        store.updateSpace(spaceId) { $0.isolated = v }
                        for id in store.state.spaceTabIds(spaceId) { WebEngine.shared.destroy(id) }
                        AppDelegate.shared.focused?.refresh()
                    })).disabled(sp.isPrivate)
                }
            }
            .formStyle(.grouped)
        }
    }
    func pickBackground() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .gif, .movie, .mpeg4Movie, .quickTimeMovie]
        guard p.runModal() == .OK, let u = p.url else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
        if let size = attrs?[.size] as? Int, size > 80_000_000 { let a = NSAlert(); a.messageText = T("Fichier trop lourd (80 Mo maximum)"); a.runModal(); return }
        let ext = u.pathExtension.lowercased()
        let video = ["mp4", "mov", "m4v", "webm"].contains(ext)
        let name = (0..<16).map { _ in String("0123456789abcdef".randomElement()!) }.joined() + "." + (ext == "jpeg" ? "jpg" : ext)
        let dest = Paths.backgrounds.appendingPathComponent(name)
        do { try FileManager.default.copyItem(at: u, to: dest) } catch { return }
        store.updateSpace(spaceId) { $0.look.bg = Background(file: name, kind: video ? "video" : "image", blur: 0, dim: 0.15) }
        cleanupBackgrounds()
    }
    /// Fonds plus utilisés par aucun espace (et vieux de plus de 10 min) : supprimés.
    func cleanupBackgrounds() {
        let used = Set(store.state.spaces.compactMap { $0.look.bg?.file } + [store.state.settings.ui.ntBackground])
        for f in (try? FileManager.default.contentsOfDirectory(at: Paths.backgrounds, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where !used.contains(f.lastPathComponent) {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(d) > 600 { try? FileManager.default.removeItem(at: f) }
        }
    }
}

// MARK: - Boost (CSS / JS perso d'un site)
struct BoostEditor: View {
    @Environment(Store.self) var store
    let host: String
    @State private var css = ""
    @State private var js = ""
    @State private var enabled = true
    @State private var hue = 0.0
    @State private var font = ""
    static let fonts: [(String, String)] = [("", "Celle du site"), ("system", "Système (San Francisco)"), ("serif", "Serif (New York)"),
                                            ("rounded", "Arrondie"), ("mono", "Monospace")]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(T("Boost actif"), isOn: $enabled).onChange(of: enabled) { live() }
            GroupBox(T("Réglages rapides")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(T("Couleurs")).frame(width: 70, alignment: .leading)
                        Slider(value: $hue, in: 0...359, step: 1) { EmptyView() }
                            .onChange(of: hue) { live() }
                        Circle().fill(Color(hue: (270 + hue).truncatingRemainder(dividingBy: 360) / 360, saturation: 0.6, brightness: 0.9)).frame(width: 14, height: 14)
                        Button(T("Aucune")) { hue = 0 }.disabled(hue == 0)
                    }
                    HStack {
                        Text(T("Police")).frame(width: 70, alignment: .leading)
                        Picker("", selection: $font) { ForEach(Self.fonts, id: \.0) { Text(T($0.1)).tag($0.0) } }
                            .labelsHidden().onChange(of: font) { live() }
                    }
                    HStack {
                        Text(T("Éléments")).frame(width: 70, alignment: .leading)
                        Button(T("Masquer un élément de la page… (⇧⌘H)")) { save(delete: false); AppDelegate.shared.hideElement() }
                    }
                }.padding(4)
            }
            Text("CSS").font(.headline)
            TextEditor(text: $css).font(.system(.body, design: .monospaced)).frame(minHeight: 110).border(Color.primary.opacity(0.15))
            Text(T("JavaScript (exécuté à chaque chargement, dans la page)")).font(.headline)
            TextEditor(text: $js).font(.system(.body, design: .monospaced)).frame(minHeight: 90).border(Color.primary.opacity(0.15))
            HStack {
                if store.addons.boost(for: host) != nil { Button(T("Supprimer le Boost"), role: .destructive) { save(delete: true) } }
                Spacer()
                Button(T("Enregistrer")) { save(delete: false) }.buttonStyle(.borderedProminent).keyboardShortcut("s")
            }
        }
        .padding(16)
        .onAppear {
            let b = store.addons.boosts[host] ?? [:]
            css = b["css"] as? String ?? ""; js = b["js"] as? String ?? ""; enabled = b["enabled"] as? Bool ?? true
            hue = (b["hue"] as? NSNumber)?.doubleValue ?? 0; font = b["font"] as? String ?? ""
        }
    }
    private var value: [String: Any]? {
        css.isEmpty && js.isEmpty && hue == 0 && font.isEmpty ? nil : ["css": css, "js": js, "enabled": enabled, "hue": Int(hue), "font": font]
    }
    /// Couleurs, police : appliquées tout de suite à la page (le CSS et le JS, à l'enregistrement).
    private func live() {
        var v = store.addons.boosts[host] ?? [:]
        v["enabled"] = enabled; v["hue"] = Int(hue); v["font"] = font
        let empty = (v["css"] as? String ?? "").isEmpty && (v["js"] as? String ?? "").isEmpty && hue == 0 && font.isEmpty
        store.addons.boosts[host] = empty ? nil : v
        WebEngine.shared.addonsChanged()
    }
    func save(delete: Bool) {
        store.addons.boosts[host] = delete ? nil : value
        WebEngine.shared.addonsChanged()
        Panels.close(.boost(host))
    }
}

// MARK: - Bienvenue (premier lancement : raccourcis principaux + import)
enum Welcome {
    static func show() { Panels.show(.welcome) }
}

struct WelcomeView: View {
    @Environment(Store.self) var store
    let keys: [(String, String)] = [
        ("⌘T", T("Barre de commande : chercher, ouvrir, agir (« > » pour les actions)")), ("⌘L", T("Modifier l’adresse")),
        ("⌘S", T("Masquer la sidebar")), ("⌘D", T("Épingler l’onglet")), ("⌃Tab", T("Passer d’un onglet à l’autre (avec aperçus)")),
        ("⌥⌘← / →", T("Changer d’espace (ou balayer la sidebar à deux doigts)")), ("⇧ clic", T("Ouvrir un lien dans Peek")),
        ("⌘ clic", T("Ouvrir en arrière-plan")), ("⌃⇧=", T("Split view")), ("⇧⌘C", T("Copier le lien")), ("⇧⌘2", T("Capture d’écran")),
        ("⌥⌘R", T("Mode lecture")), ("⌘Y", T("Bibliothèque : archive, historique, captures")),
    ]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(T("Bienvenue dans Héon")).font(.largeTitle.bold())
                Text(T("Un navigateur à la Arc, natif pour macOS. Tes espaces, onglets épinglés et dossiers sont dans la sidebar ; les onglets du jour s’archivent tout seuls.")).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    ForEach(keys, id: \.0) { k, v in
                        GridRow {
                            Text(k).font(.system(.body, design: .rounded).weight(.semibold)).frame(minWidth: 90, alignment: .leading)
                            Text(v)
                        }
                    }
                }
                HStack {
                    if FileManager.default.fileExists(atPath: Importers.arcFile.path) { Button(T("Importer mes espaces d’Arc")) { AppDelegate.shared.importArc() }.buttonStyle(.borderedProminent) }
                    Button(T("Importer depuis un autre navigateur")) { AppDelegate.shared.importBrowser() }
                    Button(T("Faire de Héon le navigateur par défaut")) { AppDelegate.shared.makeDefaultBrowser() }
                }
                HStack { Spacer(); Button(T("C’est parti")) { store.mutate { $0.state_onboard() }; Panels.close(.welcome) }.keyboardShortcut(.defaultAction) }
            }
            .padding(24)
        }
    }
}

extension BrowserState {
    mutating func state_onboard() { onboarded = true }
}

import AVFoundation
/// Caméras branchées, avec le nom que WebKit montre aussi aux sites.
enum Cameras {
    static func names() -> [String] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera], mediaType: .video, position: .unspecified)
            .devices.map(\.localizedName).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
}

// MARK: - Consentement LanguageTool
/// LanguageTool envoie le texte tapé à api.languagetool.org : désactivé par défaut, activé seulement après confirmation.
@MainActor
enum LanguageToolConsent {
    static let sent = T("Le texte que tu tapes dans les champs des pages est envoyé à languagetool.org (LanguageTool, service externe) pour être corrigé. Jamais en navigation privée, ni dans les champs de mot de passe ou de carte.")

    static func confirm() -> Bool {
        let a = NSAlert()
        a.messageText = T("Activer LanguageTool ?")
        a.informativeText = sent
        a.addButton(withTitle: T("Activer"))
        a.addButton(withTitle: T("Annuler"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Activé (consentement donné) ou retiré du catalogue (consentement retiré).
    static func set(_ on: Bool) { apply(on ? .active : .available) }

    static func apply(_ st: ModuleState) {
        let s = Store.shared
        s.addons.setState("languageTool", st)
        if st == .active { s.addons.languageToolConsent = "yes" } else if st == .available { s.addons.languageToolConsent = "off" }
        s.addons.save()
        WebEngine.shared.addonsChanged()
    }

    /// Une seule fois après la mise à jour : LanguageTool était allumé (par défaut) et a été coupé par la migration.
    static func noticeIfNeeded(_ window: NSWindow?) {
        guard Store.shared.addons.languageToolConsent == "notice", let window else { return }
        let a = NSAlert()
        a.messageText = T("LanguageTool est maintenant désactivé par défaut")
        a.informativeText = T("Le correcteur LanguageTool est maintenant désactivé par défaut, car il envoie ton texte à languagetool.org. Le correcteur d’orthographe de macOS continue de marcher.")
        a.addButton(withTitle: T("Laisser désactivé"))
        a.addButton(withTitle: T("Réactiver"))
        a.beginSheetModal(for: window) { r in set(r == .alertSecondButtonReturn) }
    }
}

// MARK: - Carte d'un module du catalogue
struct ModuleCard: View {
    let module: CatalogModule
    let state: ModuleState
    let change: (ModuleState) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(T(module.name)).font(.system(size: 13, weight: .semibold))
                if state == .paused { Text(T("En pause")).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule()) }
                Spacer()
                switch state {
                case .available: Button(T("Ajouter")) { change(.active) }
                case .active:
                    Button(T("Mettre en pause")) { change(.paused) }
                    Button(T("Retirer")) { change(.available) }
                case .paused:
                    Button(T("Activer")) { change(.active) }
                    Button(T("Retirer")) { change(.available) }
                }
            }
            Text(T(module.summary)).font(.caption).foregroundStyle(.secondary)
            Text(T("Sites : {0}", module.sites == ["*"] ? T("tous les sites") : module.sites.joined(separator: ", "))).font(.caption2).foregroundStyle(.secondary)
            Text(module.services.isEmpty ? T("Services contactés : aucun") : T("Services contactés : {0}", module.services.map { T($0) }.joined(separator: ", ")))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
