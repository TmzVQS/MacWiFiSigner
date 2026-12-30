import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        // Lancé par l'agent launchd : une vérification, sans fenêtre.
        if args.contains("--check") {
            // Le journal suffit : l'agent n'écrit rien de plus, sinon agent.log grossirait sans fin
            let terminal = isatty(STDOUT_FILENO) == 1
            let outcome = Signer.check(patient: true, log: { if terminal { print($0) } })
            if terminal { print(outcome.summary) }
            exit(outcome.failed.isEmpty ? 0 : 1)
        }
        MacWiFiSignerApp.main()
    }
}

struct MacWiFiSignerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Mac Wi-Fi Signer", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 780, minHeight: 560)
        }
        .defaultSize(width: 980, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(SelfUpdate.menuTitle) { SelfUpdate.checkNow() }
                AutomaticUpdates()
            }
        }

        MenuBarExtra {
            MenuContent().environment(model)
        } label: {
            Image(systemName: model.busy ? "arrow.triangle.2.circlepath" : "checkmark.seal")
        }
    }
}

private struct AutomaticUpdates: View {
    @AppStorage(SelfUpdate.automaticKey) private var automatic = true
    var body: some View { Toggle(SelfUpdate.automaticTitle, isOn: $automatic) }
}

private struct MenuContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.nextExpiryText)
        Divider()
        Button("Signer maintenant ce qui doit l'être") { model.run(force: []) }.disabled(model.busy)
        Button("Ouvrir Mac Wi-Fi Signer…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quitter") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) { Agent.refreshIfNeeded() }
        #if !DEBUG
        SelfUpdate.start(repo: "TmzVQS/MacWiFiSigner")
        #endif
    }

    // L'icône de la barre des menus reste : fermer la fenêtre ne quitte pas l'appli.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
