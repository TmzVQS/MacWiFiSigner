import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// L'assistant : il regarde tout seul où on en est (Xcode, compte, iPhone, appli) et installe dès que tout est prêt.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var dropping = false
    @State private var link = ""
    @State private var searching = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Suis les étapes : chacune passe au vert toute seule. Aucun mot de passe n'est demandé ici, ton compte Apple reste dans Xcode.")
                    .foregroundStyle(.secondary)
                xcode
                account
                phone
                app
                finish
            }
            .page()
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 20).stroke(.tint, lineWidth: 3).padding(8) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let ipa = urls.first(where: { $0.pathExtension.lowercased() == "ipa" }) else { return false }
            model.importIPA(ipa)
            return true
        } isTargeted: { dropping = $0 }
        .task {
            while !Task.isCancelled {
                // Fenêtre cachée ou réduite : personne ne regarde, on ne lance pas les outils d'Apple pour rien
                if NSApp.windows.contains(where: { $0.canBecomeMain && $0.occlusionState.contains(.visible) }) { await model.refreshSetup() }
                try? await Task.sleep(for: .seconds(model.setupDone ? 30 : 4))
            }
        }
    }

    // MARK: - Étapes

    private var xcode: some View {
        Step(1, "Xcode", done: model.xcode == .ready) {
            switch model.xcode {
            case nil: Text("Vérification…")
            case .ready: Text("Installé et prêt.")
            case .missing:
                Text("Xcode est gratuit, dans l'App Store. C'est lui qui signe les applis. Le téléchargement est long : tu peux laisser cette fenêtre ouverte.")
                Button("Installer Xcode depuis l'App Store") { NSWorkspace.shared.open(Xcode.appStoreURL) }
            case .needsFirstLaunch:
                Text("Ouvre Xcode une fois, accepte la licence et installe ce qu'il propose (coche iOS).")
                Button("Ouvrir Xcode") { openXcode() }
            }
        }
    }

    private var account: some View {
        Step(2, "Ton compte Apple", done: model.xcode == .ready && model.accountReady) {
            if !model.accountReady {
                Text("Dans Xcode : menu Xcode › Settings… › Apple Accounts (ou Accounts), puis « + » et connecte-toi. Un compte gratuit suffit.")
                Button("Ouvrir Xcode") { openXcode() }.disabled(model.xcode != .ready)
            } else if model.teams.count == 1 {
                Text("Connecté : \(model.teams[0].person).")
            } else {
                @Bindable var model = model
                Picker("Signer avec", selection: $model.setupTeam) {
                    ForEach(model.teams) { Text($0.label).tag(Optional($0.id)) }
                }.frame(maxWidth: 420)
            }
        }
    }

    private var phone: some View {
        Step(3, "Ton iPhone ou iPad", done: model.setupDeviceReady) {
            if let d = model.setupDevice {
                if !d.paired {
                    Text("\(d.name) est branché. Déverrouille-le, touche « Se fier » et tape ton code.")
                } else if !d.reachable {
                    Text("\(d.name) n'est pas joignable. Déverrouille-le et branche-le, ou mets-le sur le même Wi-Fi que ce Mac.")
                } else if d.developerMode == "disabled" {
                    Text("Sur \(d.name) : Réglages › Confidentialité et sécurité › Mode développeur (tout en bas), active-le. L'iPhone redémarre, puis confirme « Activer ».")
                } else {
                    Text("\(d.name) est prêt (\(d.overWiFi ? "en Wi-Fi" : "par câble ; ensuite, plus besoin du câble")).")
                }
                if model.devices.count > 1 {
                    Picker("Installer sur", selection: Binding(get: { model.setupDevice?.udid }, set: { model.setupDeviceID = $0 })) {
                        ForEach(model.devices) { Text($0.name).tag(Optional($0.udid)) }
                    }.frame(maxWidth: 420)
                }
            } else {
                Text("Branche l'iPhone à ce Mac avec un câble, déverrouille-le et touche « Se fier à cet ordinateur ». Le câble ne sert que cette fois.")
            }
        }
    }

    private var app: some View {
        Step(4, "L'appli à installer", done: model.setupInstalled) {
            if let a = model.setupApp {
                Text(model.setupInstalled ? "\(a.name) est installée." : model.busy ? "\(a.name) : signature et installation…" : "\(a.name) est choisie. L'installation démarre toute seule quand les étapes 1 à 3 sont vertes.")
                if let note = model.setupNote { Text(note).font(.callout).foregroundStyle(.secondary) }
                if model.busy { ProgressView().controlSize(.small) }
                if let e = model.setupError, !model.busy {
                    Text(e).font(.callout).foregroundStyle(.orange).textSelection(.enabled).lineLimit(8)
                    Button("Réessayer") { model.installSetupApp() }
                }
            } else {
                Text("Colle le lien GitHub de l'appli : elle s'installera, puis se mettra à jour toute seule. Ou glisse ici le fichier .ipa que tu as reçu.")
            }
            HStack {
                TextField(model.setupApp == nil ? "github.com/auteur/appli" : "Une autre appli : github.com/auteur/appli", text: $link)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 320).onSubmit(fromGitHub)
                Button("Installer", action: fromGitHub).glassButton(prominent: true).disabled(GitHubIPA.parse(link) == nil)
                if searching { ProgressView().controlSize(.small) }
                Text("ou").foregroundStyle(.secondary)
                Button("Choisir un fichier .ipa…") { pick() }.glassButton()
            }
            .disabled(model.busy || searching)
            if model.setupApp == nil, let e = model.setupError { Text(e).font(.callout).foregroundStyle(.orange) }
        }
    }

    private var finish: some View {
        Step(5, "Et après, tout seul", done: model.setupInstalled && model.agentInstalled) {
            if model.setupInstalled {
                Text("Au premier lancement, si l'iPhone refuse d'ouvrir l'appli : Réglages › Général › VPN et gestion de l'appareil, touche ton compte Apple, puis « Faire confiance ».")
            }
            RenewPicker().frame(maxWidth: 420)
            Text(model.agentInstalled
                 ? "Le renouvellement automatique est activé : garde ce Mac allumé et l'iPhone sur le même Wi-Fi de temps en temps."
                 : "Le renouvellement automatique s'activera après la première installation.")
        }
    }

    private func fromGitHub() {
        guard !searching, GitHubIPA.parse(link) != nil else { return }
        searching = true
        Task {
            await model.setupFromGitHub(link)
            if model.setupError == nil { link = "" }
            searching = false
        }
    }

    private func openXcode() { if let x = Xcode.app { NSWorkspace.shared.open(x) } }

    private func pick() {
        let panel = NSOpenPanel()
        panel.message = "Choisis le fichier .ipa de l'appli"
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url { model.importIPA(url) }
    }
}

/// « Re-signer tous les… » : le même réglage dans l'assistant et dans les réglages.
struct RenewPicker: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Picker("Re-signer par le Wi-Fi", selection: $model.config.settings.renewEveryDays) {
            ForEach(1...6, id: \.self) { n in
                Text(n == 1 ? "tous les jours" : n == 3 ? "tous les 3 jours (conseillé)" : "tous les \(n) jours").tag(n)
            }
        }
        .onChange(of: model.config.settings.renewEveryDays) { model.save() }
    }
}

private struct Step<Content: View>: View {
    let number: Int, title: String, done: Bool
    @ViewBuilder let content: Content
    init(_ n: Int, _ title: String, done: Bool, @ViewBuilder content: () -> Content) {
        number = n; self.title = title; self.done = done; self.content = content()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Badge(symbol: done ? "checkmark" : "\(number)", color: done ? .green : .accentColor)
                .accessibilityHidden(false)
                .accessibilityLabel(done ? "Étape \(number) faite" : "Étape \(number)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content.fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .card()
    }
}
