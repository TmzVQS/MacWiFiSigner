import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SignedApp?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            if !model.accountConnected, !model.config.apps.isEmpty {
                HStack {
                    Label("Aucun compte Apple connecté dans Xcode : les applis ne pourront plus être prolongées.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Voir comment faire") { model.tab = 4 }
                }
                .padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider()
            TabView(selection: $model.tab) {
                SetupView().tabItem { Text("Assistant") }.tag(4)
                AppsTab(editing: $editing).tabItem { Text("Applis") }.tag(0)
                DevicesTab().tabItem { Text("Appareils") }.tag(1)
                SettingsTab().tabItem { Text("Réglages") }.tag(2)
                LogTab().tabItem { Text("Journal") }.tag(3)
                HelpTab().tabItem { Text("Aide") }.tag(5)
            }
            .padding(12)
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "ipa" { model.importIPA(url) }
        }
        .sheet(item: $editing) { app in
            AppEditor(app: app) { saved in
                if let saved { model.config.apps.contains { $0.id == saved.id } ? model.upsert(saved) : model.addAndInstall(saved) } else if !model.config.apps.contains(where: { $0.id == app.id }) { GitHubIPA.delete(app.id) }
                editing = nil
            }
            .environment(model)
        }
    }

    private var header: some View {
        @Bindable var model = model
        return HStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 30)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac Wi-Fi Signer").font(.title2.bold())
                Text(model.nextExpiryText).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Signer automatiquement", isOn: Binding(get: { model.agentInstalled }, set: { model.setAgent($0) }))
                .toggleStyle(.switch)
                .help("Un agent launchd vérifie toutes les 30 minutes, et à l'ouverture de session, s'il faut re-signer une appli.")
            Button {
                model.run(force: [])
            } label: {
                if model.busy { ProgressView().controlSize(.small) } else { Text("Vérifier maintenant") }
            }
            .disabled(model.busy)
        }
        .padding(16)
        .overlay(alignment: .bottomLeading) {
            if let e = model.agentError {
                Text(e).font(.caption).foregroundStyle(.red).padding(.leading, 16).padding(.bottom, 2)
            }
        }
    }
}

// MARK: - Applis

private struct AppsTab: View {
    @Environment(AppModel.self) private var model
    @Binding var editing: SignedApp?
    @State private var adding = false
    @State private var found: SignedApp?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { adding = true } label: { Label("Ajouter une appli…", systemImage: "plus") }
                Spacer()
                Button { model.tab = 5 } label: { Label("Comment ça marche ?", systemImage: "questionmark.circle") }
            }
            .sheet(isPresented: $adding, onDismiss: { editing = found; found = nil }) {
                AddSheet { found = $0; adding = false }.environment(model)
            }
            if model.config.apps.isEmpty {
                ContentUnavailableView("Aucune appli",
                                       systemImage: "iphone.gen3",
                                       description: Text("Clique sur « Ajouter une appli… » et colle son lien GitHub, ou choisis son fichier. Elle sera ensuite renouvelée toute seule."))
            } else {
                List {
                    ForEach(DeviceFamily.allCases) { family in
                        let apps = model.apps(in: family)
                        if !apps.isEmpty {
                            Section {
                                // La même appli peut être dans les deux parties : sans identité propre, la liste confondrait ses lignes
                                ForEach(apps.map { FamilyApp(app: $0, family: family) }) { row in
                                    AppRow(app: row.app, family: family, editing: $editing)
                                }
                            } header: {
                                Label("\(family.rawValue) · \(apps.count) appli\(apps.count > 1 ? "s" : "")", systemImage: family.symbol)
                                    .font(.title3.bold()).foregroundStyle(.primary).padding(.vertical, 4)
                            }
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            if !model.liveLog.isEmpty {
                ScrollView {
                    Text(model.liveLog.suffix(30).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 120)
                .padding(6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

private struct FamilyApp: Identifiable {
    let app: SignedApp, family: DeviceFamily
    var id: String { "\(family.rawValue)-\(app.id)" }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: SignedApp
    let family: DeviceFamily
    @Binding var editing: SignedApp?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: app.kind == .project ? "hammer.fill" : "shippingbox.fill")
                .font(.title2).foregroundStyle(app.enabled ? Color.accentColor : .secondary).frame(width: 28)
                .help(app.kind == .project ? "Compilée depuis son projet Xcode : les nouvelles versions peuvent arriver toutes seules"
                                           : "Installée depuis un fichier .ipa : pour la mettre à jour, colle son lien GitHub dans « Modifier »")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).font(.headline)
                    if !app.enabled { Text("en pause").font(.caption).foregroundStyle(.secondary) }
                }
                Text(kindText).font(.caption).foregroundStyle(.secondary)
                    .help(app.source ?? (app.path as NSString).abbreviatingWithTildeInPath)
                let targets = model.targets(app, in: family)
                let records = model.records(for: app).filter { targets.contains($0.deviceUDID) }
                if records.isEmpty {
                    Text("Pas encore installée par Mac Wi-Fi Signer").font(.caption).foregroundStyle(.orange)
                }
                ForEach(records, id: \.deviceUDID) { r in
                    let left = r.expiresAt.timeIntervalSinceNow
                    Label(left > 0 ? "\(r.deviceName) : valable encore \(Format.duration(left))" : "\(r.deviceName) : expirée",
                          systemImage: left > 24 * 3600 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(left > 24 * 3600 ? Color.green : .orange)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Button("Signer maintenant") { model.run(force: [app.id], only: model.targets(app, in: family)) }.disabled(model.busy)
                HStack {
                    if app.followsUpdates {
                        Button { model.run(force: [], among: [app.id]) } label: { Image(systemName: "arrow.clockwise") }
                            .disabled(model.busy)
                            .help("Chercher une nouvelle version maintenant, et l'installer s'il y en a une")
                    }
                    Button("Modifier") { editing = app }
                    Button(role: .destructive) { model.remove(app, from: family) } label: { Image(systemName: "trash") }
                        .help("Retirer de cette liste (l'appli reste sur l'\(family.rawValue) jusqu'à la fin de sa signature)")
                }
            }
        }
        .padding(.vertical, 4)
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
            Text("Ajouter une appli").font(.title3.bold())
            choice("link", "Un lien GitHub (le plus simple)",
                   "Colle l'adresse de la page GitHub de l'appli. Elle s'installe, puis se met à jour toute seule.") {
                HStack {
                    TextField("github.com/auteur/appli", text: $link).textFieldStyle(.roundedBorder).onSubmit(search)
                    Button("Continuer", action: search).keyboardShortcut(.defaultAction).disabled(GitHubIPA.parse(link) == nil)
                }
            }
            choice("shippingbox.fill", "Un fichier .ipa",
                   "Le fichier d'une appli, reçu ou téléchargé. Il ne se met pas à jour tout seul.") {
                Button("Choisir le fichier…") { pick(project: false) }
            }
            choice("hammer.fill", "Un projet Xcode sur ce Mac",
                   "Le code d'une appli. Si son dossier vient de GitHub (récupéré avec git), les nouvelles versions arrivent toutes seules.") {
                Button("Choisir le projet…") { pick(project: true) }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if searching { ProgressView().controlSize(.small); Text("Lecture de l'appli…").foregroundStyle(.secondary) }
                Spacer()
                Button("Annuler") { done(nil) }.keyboardShortcut(.cancelAction)
            }
        }
        .disabled(searching)
        .padding(20)
        .frame(width: 520)
    }

    private func choice(_ symbol: String, _ title: String, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                action()
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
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
            Text(isNew ? "Installer \(app.name)" : app.name).font(.title3.bold())
            Form {
                TextField("Nom affiché", text: $app.name)
                Section("Mises à jour") { updates }
                Section("Appareils") {
                    if model.devices.isEmpty {
                        Text("Aucun iPhone ou iPad connu : voir l'onglet « Assistant ».").foregroundStyle(.secondary)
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
                        Text("Aucun compte Apple trouvé : suis l'étape 2 de l'onglet « Assistant ».").font(.caption).foregroundStyle(.orange)
                    }
                }
                Section {
                    DisclosureGroup("Réglages avancés (rien à changer d'habitude)", isExpanded: $advanced) { advancedFields }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Annuler") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Installer" : "Enregistrer") { done(app) }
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
        Picker("Compte Apple (équipe)", selection: Binding(get: { app.teamID ?? "" }, set: { app.teamID = $0.isEmpty ? nil : $0 })) {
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Les iPhone et iPad que Xcode connaît.").foregroundStyle(.secondary)
                Spacer()
                Button(model.loadingDevices ? "Recherche…" : "Actualiser") { model.refreshDevices() }.disabled(model.loadingDevices)
            }
            if model.devices.isEmpty && !model.loadingDevices {
                ContentUnavailableView("Aucun appareil", systemImage: "iphone.slash",
                                       description: Text("Branche l'iPhone une fois par câble et suis l'onglet « Assistant »."))
            }
            List(model.devices) { d in
                HStack {
                    Image(systemName: d.overWiFi ? "wifi" : (d.reachable ? "cable.connector" : "iphone.slash"))
                        .foregroundStyle(d.reachable ? Color.green : .secondary).frame(width: 24)
                    VStack(alignment: .leading) {
                        Text(d.name).font(.headline)
                        Text([d.model, d.osVersion.isEmpty ? "" : "iOS \(d.osVersion)"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(d.status).foregroundStyle(d.reachable ? .primary : .secondary)
                }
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
        .formStyle(.grouped)
        .onChange(of: model.config.settings) { model.save() }
    }
}

// MARK: - Journal

private struct LogTab: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""

    var body: some View {
        VStack(alignment: .trailing) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? "Le journal est vide." : text)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .id("bas")
                }
                .onAppear { reload(); proxy.scrollTo("bas", anchor: .bottom) }
                .onChange(of: model.liveLog.count) { reload(); proxy.scrollTo("bas", anchor: .bottom) }
            }
            Button("Actualiser") { reload() }
        }
    }

    private func reload() {
        text = model.logText().split(separator: "\n").suffix(400).joined(separator: "\n")
    }
}
