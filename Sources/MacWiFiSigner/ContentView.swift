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
            }
            .padding(12)
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "ipa" { model.importIPA(url) }
        }
        .sheet(item: $editing) { app in
            AppEditor(app: app) { saved in
                if let saved { model.upsert(saved) } else if !model.config.apps.contains(where: { $0.id == app.id }) { GitHubIPA.delete(app.id) }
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
    @State private var addingFromGitHub = false
    @State private var found: SignedApp?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Ajouter un projet Xcode…") { pick(project: true) }
                Button("Ajouter un .ipa…") { pick(project: false) }
                Button("Ajouter depuis GitHub…") { addingFromGitHub = true }
                Spacer()
            }
            .sheet(isPresented: $addingFromGitHub, onDismiss: { editing = found; found = nil }) {
                GitHubSheet { found = $0; addingFromGitHub = false }.environment(model)
            }
            if model.config.apps.isEmpty {
                ContentUnavailableView("Aucune appli",
                                       systemImage: "iphone.gen3",
                                       description: Text("Ajoute un projet Xcode (le tien, comme MeloDyx) ou un .ipa : Mac Wi-Fi Signer le signera de nouveau avant la fin des 7 jours."))
            } else {
                List {
                    ForEach(DeviceFamily.allCases) { family in
                        let apps = model.apps(in: family)
                        if !apps.isEmpty {
                            Section {
                                ForEach(apps) { app in AppRow(app: app, family: family, editing: $editing) }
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

    private func pick(project: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        if project {
            panel.message = "Choisis le projet (.xcodeproj) ou l'espace de travail (.xcworkspace) de l'appli"
            panel.allowedContentTypes = [UTType(filenameExtension: "xcodeproj"), UTType(filenameExtension: "xcworkspace")].compactMap { $0 }
        } else {
            panel.message = "Choisis le fichier .ipa de l'appli"
            panel.allowedContentTypes = [UTType(filenameExtension: "ipa")].compactMap { $0 }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var app = SignedApp(name: url.deletingPathExtension().lastPathComponent,
                            kind: project ? .project : .ipa, path: url.path)
        app.teamID = model.teams.first?.id
        if project { app.teamID = nil }
        editing = app
    }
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
                                           : "Installée depuis un fichier .ipa : pour la mettre à jour, dépose le nouveau fichier dans l'assistant, ou donne son dépôt GitHub dans « Modifier »")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).font(.headline)
                    if !app.enabled { Text("en pause").font(.caption).foregroundStyle(.secondary) }
                }
                Text(app.kind == .project ? "Projet \(app.scheme ?? "?") · \(app.configuration)" : ipaText)
                    .font(.caption).foregroundStyle(.secondary)
                Text(app.source ?? (app.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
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

    private var ipaText: String {
        guard app.source != nil else { return "Fichier .ipa" }
        guard let card = GitHubIPA.card(app.id) else { return "Dernier .ipa de GitHub" }
        return "Dernier .ipa de GitHub · version \(card.version)"
    }
}

/// Demande le dépôt, télécharge son dernier .ipa, puis passe la main à la fiche de l'appli.
private struct GitHubSheet: View {
    @Environment(AppModel.self) private var model
    let done: (SignedApp?) -> Void
    @State private var link = ""
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Suivre un .ipa sur GitHub").font(.title3.bold())
            Text("Le dernier .ipa des releases du dépôt est installé, puis chaque nouvelle version arrive toute seule. Le dépôt doit être public.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("github.com/auteur/depot", text: $link).textFieldStyle(.roundedBorder).onSubmit(search).disabled(searching)
            if let error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if searching { ProgressView().controlSize(.small); Text("Téléchargement…").foregroundStyle(.secondary) }
                Spacer()
                Button("Annuler") { done(nil) }.keyboardShortcut(.cancelAction).disabled(searching)
                Button("Continuer", action: search).keyboardShortcut(.defaultAction).disabled(searching || GitHubIPA.parse(link) == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func search() {
        guard !searching, GitHubIPA.parse(link) != nil else { return }
        searching = true
        error = nil
        Task {
            do { done(try await model.appFromGitHub(link)) } catch { self.error = error.localizedDescription }
            searching = false
        }
    }
}

private struct AppEditor: View {
    @Environment(AppModel.self) private var model
    @State var app: SignedApp
    let done: (SignedApp?) -> Void
    @State private var schemes: [String] = []
    @State private var loadingSchemes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(app.kind == .project ? "Projet Xcode" : "Fichier .ipa").font(.title3.bold())
            Form {
                TextField("Nom affiché", text: $app.name)
                LabeledContent("Fichier") {
                    Text((app.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                }
                if app.kind == .project {
                    Picker("Schéma", selection: Binding(get: { app.scheme ?? "" }, set: { app.scheme = $0 })) {
                        if loadingSchemes { Text("Lecture…").tag("") }
                        ForEach(schemes, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Configuration", selection: $app.configuration) {
                        Text("Release").tag("Release")
                        Text("Debug").tag("Debug")
                    }
                    Toggle("Récupérer le code à jour avant de compiler (git pull)", isOn: $app.gitPull)
                }
                Picker("Équipe", selection: Binding(get: { app.teamID ?? "" }, set: { app.teamID = $0.isEmpty ? nil : $0 })) {
                    if app.kind == .project { Text("Celle du projet").tag("") }
                    ForEach(model.teams) { Text($0.label).tag($0.id) }
                }
                if model.teams.isEmpty {
                    Text("Aucun certificat « Apple Development » : connecte ton identifiant Apple dans Xcode › Réglages › Comptes, puis ouvre un projet une fois.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if app.kind == .ipa {
                    TextField("Dépôt GitHub (facultatif)", text: Binding(get: { app.source ?? "" },
                                                                         set: { app.source = $0.isEmpty ? nil : $0 }),
                              prompt: Text("github.com/auteur/depot"))
                    Text("Le dernier .ipa publié dans ce dépôt est cherché toutes les 30 minutes et à chaque signature, puis installé tout seul.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let s = app.source, GitHubIPA.parse(s) == nil {
                        Text("Ce lien n'est pas un dépôt GitHub.").font(.caption).foregroundStyle(.orange)
                    }
                    TextField("Identifiant de bundle (facultatif)", text: Binding(get: { app.bundleIDOverride ?? "" },
                                                                                set: { app.bundleIDOverride = $0.isEmpty ? nil : $0 }))
                    Text("Laisse vide pour garder celui du .ipa. Un compte gratuit ne peut pas reprendre l'identifiant d'un autre développeur : mets-en un à toi, par exemple com.tonnom.appli. Les extensions (widgets…) du .ipa sont retirées.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Appareils") {
                    if model.devices.isEmpty {
                        Text("Aucun iPhone connu : voir l'onglet « Assistant ».").foregroundStyle(.secondary)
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
                Toggle("Signer automatiquement cette appli", isOn: $app.enabled)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Annuler") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Enregistrer") { done(app) }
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
            loadingSchemes = true
            let path = app.path
            let found = await Task.detached { Builder.schemes(of: path) }.value
            schemes = found
            if app.scheme == nil || !(found.contains(app.scheme!)) { app.scheme = found.first }
            loadingSchemes = false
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
