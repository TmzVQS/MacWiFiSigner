import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Les pages de la barre latérale. Les numéros sont ceux de `AppModel.tab`.
enum Page: Int, CaseIterable, Identifiable {
    case apps = 0, devices = 1, setup = 4, help = 5, log = 3, settings = 2
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .apps: "Applis"
        case .devices: "Appareils"
        case .setup: "Assistant"
        case .help: "Aide"
        case .log: "Journal"
        case .settings: "Réglages"
        }
    }
    var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .devices: "ipad.and.iphone"
        case .setup: "wand.and.stars"
        case .help: "questionmark.circle"
        case .log: "list.bullet.rectangle"
        case .settings: "gearshape"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SignedApp?
    @State private var adding = false
    @State private var found: SignedApp?

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Int?>(get: { model.tab }, set: { if let t = $0 { model.tab = t } })) {
                Section { rows([.apps, .devices]) }
                Section("Démarrer") { rows([.setup, .help]) }
                Section("Suivi") { rows([.log, .settings]) }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Backdrop() }
                .navigationTitle((Page(rawValue: model.tab) ?? .apps).title)
                .toolbar { toolbar }
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "ipa" { model.importIPA(url) }
        }
        .sheet(isPresented: $adding, onDismiss: { editing = found; found = nil }) {
            AddSheet { found = $0; adding = false }.environment(model)
        }
        .sheet(item: $editing) { app in
            AppEditor(app: app) { saved in
                let known = model.config.apps.contains { $0.id == app.id }
                if let saved {
                    if known { model.upsert(saved) } else { model.addAndInstall(saved) }
                } else if !known {
                    GitHubIPA.delete(app.id)
                }
                editing = nil
            }
            .environment(model)
        }
    }

    private func rows(_ pages: [Page]) -> some View {
        ForEach(pages) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
    }

    @ViewBuilder private var detail: some View {
        switch Page(rawValue: model.tab) ?? .apps {
        case .apps: AppsTab(editing: $editing, adding: $adding)
        case .devices: DevicesTab()
        case .setup: SetupView()
        case .help: HelpTab()
        case .log: LogTab()
        case .settings: SettingsTab()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Les mêmes boutons sur toutes les pages : sinon la barre change de hauteur et le contenu saute
        ToolbarItem(placement: .primaryAction) {
            if model.tab == Page.devices.rawValue {
                Button { model.refreshDevices() } label: { Label("Actualiser", systemImage: "arrow.clockwise") }
                    .disabled(model.loadingDevices)
                    .help("Chercher de nouveau les appareils")
            } else {
                Button { model.run(force: []) } label: { Label("Chercher les mises à jour", systemImage: "arrow.clockwise") }
                    .disabled(model.busy)
                    .help("Chercher les nouvelles versions et renouveler ce qui doit l'être")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { adding = true } label: { Label("Ajouter une appli", systemImage: "plus") }
                .help("Ajouter une appli")
        }
    }
}

// MARK: - Applis

private struct AppsTab: View {
    @Environment(AppModel.self) private var model
    @Binding var editing: SignedApp?
    @Binding var adding: Bool

    var body: some View {
        if model.config.apps.isEmpty {
            ContentUnavailableView {
                Label("Aucune appli", systemImage: "square.grid.2x2")
            } description: {
                Text("Colle le lien GitHub d'une appli, ou choisis son fichier. Elle sera ensuite renouvelée toute seule.")
            } actions: {
                Button("Ajouter une appli…") { adding = true }.glassButton(prominent: true).controlSize(.large)
                Button("Comment ça marche ?") { model.tab = Page.help.rawValue }.buttonStyle(.link)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    StatusPanel()
                    ForEach(DeviceFamily.allCases) { family in
                        let apps = model.apps(in: family)
                        if !apps.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(family.rawValue, systemImage: family.symbol).font(.title2.bold())
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
                                    // La même appli peut être dans les deux parties : chaque carte a sa propre identité
                                    ForEach(apps.map { FamilyApp(app: $0, family: family) }) { item in
                                        AppCard(app: item.app, family: family, editing: $editing)
                                    }
                                }
                            }
                        }
                    }
                }
                .page(maxWidth: 1100)
            }
        }
    }
}

/// En haut de l'onglet : tout va bien, ou ce qu'il y a à faire.
private struct StatusPanel: View {
    @Environment(AppModel.self) private var model

    private var failure: String? { model.busy ? nil : model.liveLog.last { $0.contains("✗") } ?? model.failing }
    private var expired: Bool {
        model.config.apps.contains { app in app.enabled && model.records(for: app).contains { $0.expiresAt < Date() } }
    }
    private var color: Color { failure != nil || expired || !model.accountConnected ? .orange : .accentColor }

    var body: some View {
        HStack(spacing: 16) {
            if model.busy {
                ProgressView().controlSize(.large).frame(width: 46, height: 46)
            } else {
                Image(systemName: color == .orange ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .font(.system(size: 38)).symbolRenderingMode(.hierarchical).foregroundStyle(color)
                    .frame(width: 46, height: 46)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.bold())
                Text(detail).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                if failure != nil { Button("Voir le journal") { model.tab = Page.log.rawValue }.buttonStyle(.link) }
                if !model.accountConnected { Button("Voir comment faire") { model.tab = Page.setup.rawValue }.buttonStyle(.link) }
                if let e = model.agentError { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 12) {
                Toggle("Automatique", isOn: Binding(get: { model.agentInstalled }, set: { model.setAgent($0) }))
                    .toggleStyle(.switch)
                    .help("Vérifie toutes les 30 minutes, même fenêtre fermée, s'il faut renouveler ou mettre à jour une appli.")
                Button { model.run(force: []) } label: { Label("Chercher les mises à jour", systemImage: "arrow.clockwise") }
                    .glassButton().disabled(model.busy)
                    .help("Chercher une nouvelle version de toutes les applis et l'installer")
                Button { model.signAll() } label: { Label("Tout signer maintenant", systemImage: "signature") }
                    .glassButton().disabled(model.busy || !model.config.apps.contains(where: \.enabled))
                    .help("Réinstaller toutes les applis tout de suite, pour 7 jours de plus (sauf celles en pause)")
            }
            .fixedSize()
        }
        .padding(18)
        .glassPanel(tint: color)
    }

    private var title: String {
        if model.busy { return model.liveLog.contains { $0.contains("▸") } ? "Signature en cours…" : "Vérification en cours…" }
        if !model.accountConnected { return "Compte Apple déconnecté" }
        if failure != nil { return "Une appli n'a pas pu être installée" }
        if expired { return "Une appli a expiré" }
        return model.agentInstalled ? "Tout est en ordre" : "Renouvellement automatique coupé"
    }

    private var detail: String {
        if model.busy { return model.liveLog.last?.trimmingCharacters(in: .whitespaces) ?? "Recherche des appareils…" }
        if !model.accountConnected { return "Reconnecte-le dans Xcode, sinon les applis ne pourront plus être prolongées." }
        // Demandé à la main et rien n'a pu être fait : le dire, au lieu de « tout est en ordre »
        return failure ?? model.updateReport.map { "\($0)\n\(model.nextExpiryText)" } ?? (model.liveLog.last.flatMap { $0.hasPrefix("Rien à faire") || $0.hasPrefix("signée") ? nil : $0 }) ?? model.nextExpiryText
    }
}

private struct FamilyApp: Identifiable {
    let app: SignedApp, family: DeviceFamily
    var id: String { "\(family.rawValue)-\(app.id)" }
}

private struct AppCard: View {
    @Environment(AppModel.self) private var model
    let app: SignedApp
    let family: DeviceFamily
    @Binding var editing: SignedApp?

    var body: some View {
        let targets = model.targets(app, in: family)
        let records = model.records(for: app).filter { targets.contains($0.deviceUDID) }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AppIconView(app: app, installedAt: records.map(\.installedAt).max())
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Label(app.followsUpdates ? "Mises à jour automatiques" : "Pas de mise à jour auto",
                          systemImage: app.followsUpdates ? "arrow.triangle.2.circlepath" : "pin")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(kindText)
                    if !app.enabled { Label("En pause", systemImage: "pause.circle.fill").font(.caption).foregroundStyle(.orange) }
                }
                Spacer(minLength: 0)
            }
            Divider()
            if records.isEmpty {
                Label("Pas encore installée", systemImage: "clock").font(.callout).foregroundStyle(.orange).frame(minHeight: 38)
            }
            ForEach(records, id: \.deviceUDID) { r in
                let left = r.expiresAt.timeIntervalSinceNow
                HStack(spacing: 10) {
                    DaysRing(remaining: left)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.deviceName).font(.callout.weight(.medium)).lineLimit(1)
                        Text(left > 0 ? "Valable encore \(Format.duration(left))" : "Signature expirée")
                            .font(.caption).foregroundStyle(left > 24 * 3600 ? Color.secondary : .orange)
                    }
                }
            }
            HStack {
                Button { model.run(force: [app.id], only: targets) } label: { Text("Signer maintenant").padding(.horizontal, 4) }
                    .glassButton().disabled(model.busy)
                    .help("Réinstaller l'appli tout de suite, pour 7 jours de plus")
                Spacer()
                Button("Modifier") { editing = app }.glassButton()
                Menu {
                    if app.followsUpdates {
                        Button("Chercher une nouvelle version", systemImage: "arrow.clockwise") { model.run(force: [], among: [app.id]) }
                            .disabled(model.busy)
                        Divider()
                    }
                    Button("Retirer de la liste \(family.rawValue)", systemImage: "trash", role: .destructive) { model.remove(app, from: family) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button).menuIndicator(.hidden).glassButton().fixedSize()
                .help("Autres actions")
                .accessibilityLabel("Autres actions")
            }
        }
        .card()
    }

    private var kindText: String {
        let updates = app.followsUpdates ? "se met à jour toute seule depuis GitHub" : "pas de mise à jour automatique"
        if app.kind == .project { return "Projet Xcode · \(updates)" }
        let version = app.source == nil ? nil : GitHubIPA.card(app.id)?.version
        return "Fichier .ipa\(version.map { " \($0)" } ?? "") · \(updates)"
    }
}

/// « Ajouter une appli » : les trois façons, expliquées, la plus simple en premier.
struct AddSheet: View {
    @Environment(AppModel.self) private var model
    let done: (SignedApp?) -> Void
    @State private var link = ""
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ajouter une appli").font(.title2.bold())
            choice("link", "Un lien GitHub (le plus simple)",
                   "Colle l'adresse de la page GitHub de l'appli. Elle s'installe, puis se met à jour toute seule.") {
                HStack {
                    TextField("github.com/auteur/appli", text: $link).textFieldStyle(.roundedBorder).onSubmit(search)
                    Button("Continuer", action: search).glassButton(prominent: true).keyboardShortcut(.defaultAction).disabled(GitHubIPA.parse(link) == nil)
                }
            }
            choice("shippingbox.fill", "Un fichier .ipa",
                   "Le fichier d'une appli, reçu ou téléchargé. Il ne se met pas à jour tout seul.") {
                Button("Choisir le fichier…") { pick(project: false) }.glassButton()
            }
            choice("hammer.fill", "Un projet Xcode sur ce Mac",
                   "Le code d'une appli. Si son dossier vient de GitHub (récupéré avec git), les nouvelles versions arrivent toutes seules.") {
                Button("Choisir le projet…") { pick(project: true) }.glassButton()
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if searching { ProgressView().controlSize(.small); Text("Lecture de l'appli…").foregroundStyle(.secondary) }
                Spacer()
                Button("Annuler") { done(nil) }.glassButton().keyboardShortcut(.cancelAction)
            }
        }
        .disabled(searching)
        .padding(20)
        .frame(width: 520)
    }

    private func choice(_ symbol: String, _ title: String, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Badge(symbol: symbol)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                action()
            }
            Spacer(minLength: 0)
        }
        .card(padding: 14)
    }

    private func search() {
        guard GitHubIPA.parse(link) != nil else { return }
        prepare { try await model.appFromGitHub(link) }
    }

    private func prepare(_ make: @escaping @MainActor () async throws -> SignedApp) {
        guard !searching else { return }
        searching = true
        error = nil
        Task {
            do { done(try await make()) } catch { self.error = error.localizedDescription }
            searching = false
        }
    }

    private func pick(project: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = project ? "Choisis le projet (.xcodeproj ou .xcworkspace) dans le dossier de l'appli" : "Choisis le fichier .ipa de l'appli"
        panel.allowedContentTypes = (project ? ["xcodeproj", "xcworkspace"] : ["ipa"]).compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if project {
            done(SignedApp(name: url.deletingPathExtension().lastPathComponent, kind: .project, path: url.path))
        } else {
            prepare { try await model.appFromFile(url) }
        }
    }
}

struct AppEditor: View {
    @Environment(AppModel.self) private var model
    @State var app: SignedApp
    let done: (SignedApp?) -> Void
    @State private var schemes: [String] = []
    @State private var loading = false
    /// Adresse GitHub du dossier du projet.
    @State private var gitHub: String?
    @State private var advanced = false

    private var isNew: Bool { !model.config.apps.contains { $0.id == app.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AppIconView(app: app, installedAt: nil, size: 48)
                Text(isNew ? "Installer \(app.name)" : app.name).font(.title2.bold())
            }
            Form {
                TextField("Nom affiché", text: $app.name)
                Section("Mises à jour") { updates }
                Section("Appareils") {
                    if model.devices.isEmpty {
                        Text("Aucun iPhone ou iPad connu : voir la page « Assistant ».").foregroundStyle(.secondary)
                    }
                    Toggle("Tous les iPhone et iPad", isOn: Binding(get: { app.devices.isEmpty }, set: { all in
                        app.devices = all ? [] : model.devices.map(\.udid)
                    }))
                    if !app.devices.isEmpty {
                        ForEach(model.devices) { d in
                            Toggle(d.name, isOn: Binding(get: { app.devices.contains(d.udid) }, set: { on in
                                if on { app.devices.append(d.udid) } else { app.devices.removeAll { $0 == d.udid } }
                            }))
                        }
                    }
                }
                Section {
                    Toggle("Renouveler automatiquement avant la fin des 7 jours", isOn: $app.enabled)
                    if model.teams.isEmpty {
                        Text("Aucun compte Apple trouvé : suis l'étape 2 de la page « Assistant ».").font(.caption).foregroundStyle(.orange)
                    }
                }
                Section {
                    DisclosureGroup("Réglages avancés (rien à changer d'habitude)", isExpanded: $advanced) { advancedFields }
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Annuler") { done(nil) }.glassButton().keyboardShortcut(.cancelAction)
                Button(isNew ? "Installer" : "Enregistrer") { done(app) }
                    .glassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(app.name.isEmpty || (app.kind == .project && (app.scheme ?? "").isEmpty)
                              || (app.kind == .ipa && (app.teamID ?? "").isEmpty)
                              || (app.source.map { GitHubIPA.parse($0) == nil } ?? false))
            }
        }
        .padding(20)
        .frame(width: 560, height: 600)
        .task {
            guard app.kind == .project else { return }
            loading = true
            let path = app.path
            let (address, found) = await Task.detached { (Builder.gitHubAddress(projectPath: path), Builder.schemes(of: path)) }.value
            gitHub = address
            if isNew, address != nil { app.gitPull = true }
            schemes = found
            if app.scheme == nil || !(found.contains(app.scheme!)) { app.scheme = found.first }
            loading = false
        }
    }

    /// L'identifiant d'un .ipa finit par celui de l'équipe : il suit le changement.
    private func changeTeam(_ team: String) {
        if app.kind == .ipa, let old = app.teamID?.lowercased(), !team.isEmpty,
           let id = app.bundleIDOverride, id.hasSuffix(".\(old)") {
            app.bundleIDOverride = Builder.personalBundleID(String(id.dropLast(old.count + 1)), team: team)
        }
        app.teamID = team.isEmpty ? nil : team
    }

    @ViewBuilder private var updates: some View {
        if app.kind == .ipa {
            TextField("Lien GitHub", text: Binding(get: { app.source ?? "" }, set: { app.source = $0.isEmpty ? nil : $0 }),
                      prompt: Text("github.com/auteur/appli"))
            if let s = app.source, GitHubIPA.parse(s) == nil {
                Text("Ce lien n'est pas une page GitHub.").font(.caption).foregroundStyle(.orange)
            } else {
                Text(app.source == nil
                     ? "Sans lien, l'appli reste à cette version. Colle l'adresse de sa page GitHub pour qu'elle se mette à jour toute seule."
                     : "Chaque nouvelle version publiée sur cette page s'installe toute seule.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if loading {
            Text("Lecture du projet…").foregroundStyle(.secondary)
        } else if let gitHub {
            LabeledContent("Lien GitHub") { Text(gitHub).textSelection(.enabled) }
            Toggle("Installer les nouvelles versions toutes seules", isOn: $app.gitPull)
            Text("Le lien vient du dossier du projet, il n'y a rien à coller.").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Ce dossier n'est pas relié à GitHub : c'est le code présent sur ce Mac qui est installé.")
                .font(.caption).foregroundStyle(.secondary)
            // Un dépôt git hébergé ailleurs peut être suivi aussi
            if app.gitPull { Toggle("Récupérer le code à jour (git pull)", isOn: $app.gitPull) }
        }
    }

    @ViewBuilder private var advancedFields: some View {
        LabeledContent("Fichier") {
            Text((app.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
        }
        if app.kind == .project {
            Picker("Schéma", selection: Binding(get: { app.scheme ?? "" }, set: { app.scheme = $0 })) {
                if loading { Text("Lecture…").tag("") }
                ForEach(schemes, id: \.self) { Text($0).tag($0) }
            }
            Picker("Configuration", selection: $app.configuration) {
                Text("Release").tag("Release")
                Text("Debug").tag("Debug")
            }
        }
        Picker("Compte Apple (équipe)", selection: Binding(get: { app.teamID ?? "" }, set: { changeTeam($0) })) {
            if app.kind == .project { Text("Celle du projet").tag("") }
            ForEach(model.teams) { Text($0.label).tag($0.id) }
        }
        if app.kind == .ipa {
            TextField("Identifiant de l'appli", text: Binding(get: { app.bundleIDOverride ?? "" },
                                                              set: { app.bundleIDOverride = $0.isEmpty ? nil : $0 }))
            Text("Rempli tout seul. Le changer installerait une deuxième copie de l'appli. Les extensions (widgets…) du .ipa sont retirées.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Appareils

private struct DevicesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.devices.isEmpty {
            if model.loadingDevices {
                ProgressView("Recherche des appareils…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Aucun appareil", systemImage: "iphone.slash")
                } description: {
                    Text("Branche l'iPhone ou l'iPad une fois par câble et suis l'assistant.")
                } actions: {
                    Button("Ouvrir l'assistant") { model.tab = Page.setup.rawValue }.glassButton(prominent: true)
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(model.devices) { d in
                        HStack(spacing: 14) {
                            Badge(symbol: d.family.symbol, color: d.reachable ? .accentColor : .gray, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).font(.headline)
                                Text([d.model, d.osVersion.isEmpty ? "" : "\(d.family == .iPad ? "iPadOS" : "iOS") \(d.osVersion)"]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label(d.status.prefix(1).uppercased() + d.status.dropFirst(),
                                  systemImage: d.overWiFi && d.reachable ? "wifi" : d.reachable ? "cable.connector" : "moon.zzz")
                                .font(.callout).foregroundStyle(d.reachable ? Color.green : .secondary)
                        }
                        .card()
                    }
                }
                .page()
            }
        }
    }
}

// MARK: - Réglages

private struct SettingsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Quand re-signer") {
                RenewPicker()
                Text("Chaque signature repart pour 7 jours avec un compte gratuit, et ne coûte rien. Tous les 3 jours laisse 4 jours de marge si le Mac est éteint ou l'iPhone absent. L'appli se ferme pendant la réinstallation : tous les jours la coupe plus souvent, pour rien de plus.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Connexion") {
                Toggle("Seulement par le Wi-Fi (jamais par câble)", isOn: $model.config.settings.wifiOnly)
                Text("L'iPhone et le Mac doivent être sur le même réseau. L'iPhone peut être verrouillé, mais pas éteint.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Prévenir quand une appli est signée ou en cas d'échec", isOn: $model.config.settings.notifications)
            }
            Section("Fichiers") {
                LabeledContent("Dossier") {
                    Button((Store.folder.path as NSString).abbreviatingWithTildeInPath) {
                        NSWorkspace.shared.open(Store.folder)
                    }.buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .onChange(of: model.config.settings) { model.save() }
    }
}

// MARK: - Journal

private struct LogTab: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "Le journal est vide." : text)
                    .font(.system(.callout, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .card()
                    .page(maxWidth: 1100)
                    .id("bas")
            }
            .onAppear { reload(); proxy.scrollTo("bas", anchor: .bottom) }
            .onChange(of: model.liveLog.count) { reload(); proxy.scrollTo("bas", anchor: .bottom) }
            .onChange(of: model.state.lastRun) { reload() }
        }
    }

    private func reload() {
        text = model.logText().split(separator: "\n").suffix(400).joined(separator: "\n")
    }
}
