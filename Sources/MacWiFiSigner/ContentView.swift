import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SignedApp?
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            TabView(selection: $tab) {
                AppsTab(editing: $editing).tabItem { Text("Applis") }.tag(0)
                DevicesTab().tabItem { Text("Appareils") }.tag(1)
                SettingsTab().tabItem { Text("Réglages") }.tag(2)
                LogTab().tabItem { Text("Journal") }.tag(3)
                HelpTab().tabItem { Text("Premiers pas") }.tag(4)
            }
            .padding(12)
        }
        .sheet(item: $editing) { app in
            AppEditor(app: app) { saved in
                if let saved { model.upsert(saved) }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Ajouter un projet Xcode…") { pick(project: true) }
                Button("Ajouter un .ipa…") { pick(project: false) }
                Spacer()
            }
            if model.config.apps.isEmpty {
                ContentUnavailableView("Aucune appli",
                                       systemImage: "iphone.gen3",
                                       description: Text("Ajoute un projet Xcode (le tien, comme MeloDyx) ou un .ipa : Mac Wi-Fi Signer le signera de nouveau avant la fin des 7 jours."))
            } else {
                List {
                    ForEach(model.config.apps) { app in AppRow(app: app, editing: $editing) }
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
    @Binding var editing: SignedApp?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: app.kind == .project ? "hammer.fill" : "shippingbox.fill")
                .font(.title2).foregroundStyle(app.enabled ? Color.accentColor : .secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).font(.headline)
                    if !app.enabled { Text("en pause").font(.caption).foregroundStyle(.secondary) }
                }
                Text(app.kind == .project ? "Projet \(app.scheme ?? "?") · \(app.configuration)" : "Fichier .ipa")
                    .font(.caption).foregroundStyle(.secondary)
                Text((app.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                let records = model.records(for: app)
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
                Button("Signer maintenant") { model.run(force: [app.id]) }.disabled(model.busy)
                HStack {
                    Button("Modifier") { editing = app }
                    Button(role: .destructive) { model.remove(app) } label: { Image(systemName: "trash") }
                        .help("Retirer de la liste (l'appli reste sur l'iPhone jusqu'à la fin de sa signature)")
                }
            }
        }
        .padding(.vertical, 4)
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
                    TextField("Identifiant de bundle (facultatif)", text: Binding(get: { app.bundleIDOverride ?? "" },
                                                                                set: { app.bundleIDOverride = $0.isEmpty ? nil : $0 }))
                    Text("Laisse vide pour garder celui du .ipa. Un compte gratuit ne peut pas reprendre l'identifiant d'un autre développeur : mets-en un à toi, par exemple com.tonnom.appli. Les extensions (widgets…) du .ipa sont retirées.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Appareils") {
                    if model.devices.isEmpty {
                        Text("Aucun iPhone connu : voir l'onglet « Premiers pas ».").foregroundStyle(.secondary)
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
                              || (app.kind == .ipa && (app.teamID ?? "").isEmpty))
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
                                       description: Text("Branche l'iPhone une fois par câble et suis l'onglet « Premiers pas »."))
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
                Stepper(value: $model.config.settings.renewHoursBefore, in: 6...144, step: 6) {
                    Text("Quand il reste moins de \(Format.duration(model.config.settings.renewHoursBefore * 3600))")
                }
                Text("Avec un compte Apple gratuit, une appli est signée pour 7 jours. Par défaut, elle est re-signée au 6e jour, dès que l'iPhone est joignable.")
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

// MARK: - Premiers pas

private struct HelpTab: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Connecte ton identifiant Apple dans Xcode",
                     "Xcode › Réglages › Comptes › « + ». Un compte gratuit suffit : les applis sont alors signées pour 7 jours, d'où Mac Wi-Fi Signer.")
                step(2, "Branche l'iPhone une fois par câble",
                     "Déverrouille-le et touche « Se fier à cet ordinateur ». Sur l'iPhone : Réglages › Confidentialité et sécurité › Mode développeur, à activer (l'iPhone redémarre).")
                step(3, "Autorise la connexion par le Wi-Fi",
                     "Dans Xcode › Window › Devices and Simulators, choisis l'iPhone et coche « Connect via network ». Tu peux ensuite débrancher le câble.")
                step(4, "Ajoute tes applis",
                     "Onglet « Applis » : le projet Xcode de ton appli (MeloDyx…) ou un .ipa. Choisis le schéma, puis « Signer maintenant » pour la première installation.")
                step(5, "Active « Signer automatiquement »",
                     "Un agent vérifie toutes les 30 minutes. Dès qu'une appli approche de la fin de ses 7 jours et que l'iPhone est sur le même Wi-Fi, elle est reconstruite, signée et réinstallée, sans rien perdre des données de l'appli.")
                Divider()
                Text("Plusieurs Mac ? Installe Mac Wi-Fi Signer sur chacun (Mac mini, MacBook Air…) avec le même identifiant Apple : celui qui est allumé et sur le même Wi-Fi que l'iPhone s'en occupe. Un compte gratuit est limité à 3 applis installées à la fois et à 10 identifiants d'applis par semaine.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func step(_ n: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 26, height: 26).background(Circle().fill(.tint.opacity(0.2)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
