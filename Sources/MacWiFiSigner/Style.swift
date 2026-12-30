import AppKit
import SwiftUI

// L'habillage commun : verre (Liquid Glass) pour les commandes à partir de macOS 26, équivalents avant.

extension View {
    /// Fond des blocs de contenu.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(CardFill(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.06)) }
    }

    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent).buttonBorderShape(.capsule) } else { buttonStyle(.glass).buttonBorderShape(.capsule) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// Grand panneau de verre teinté.
    @ViewBuilder func glassPanel(tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(tint.opacity(0.16)), in: shape)
        } else {
            background(tint.opacity(0.12), in: shape)
        }
    }

    /// Contenu défilant d'une page : colonne centrée, marges régulières.
    func page(maxWidth: CGFloat = 760) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
    }
}

/// Blanc posé sur le fond teinté en clair, voile léger en sombre.
struct CardFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        environment.colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.72)
    }
}

/// Fond des pages : deux halos de couleur très doux, que le verre laisse deviner.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.20 : 0.17
        ZStack {
            Color(nsColor: scheme == .dark ? .windowBackgroundColor : .underPageBackgroundColor).opacity(scheme == .dark ? 1 : 0.35)
            RadialGradient(colors: [.blue.opacity(strength), .clear], center: .topLeading, startRadius: 0, endRadius: 620)
            RadialGradient(colors: [.teal.opacity(strength * 0.8), .clear], center: .topTrailing, startRadius: 0, endRadius: 560)
        }
        .ignoresSafeArea()
    }
}

/// Pastille ronde avec un symbole, comme dans Réglages Système.
struct Badge: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 34

    var body: some View {
        // Un chiffre (étapes de l'assistant) s'écrit tel quel
        (Int(symbol) != nil ? Text(symbol) : Text(Image(systemName: symbol)))
            .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Temps restant avant la fin de la signature, en anneau (plein = 7 jours).
struct DaysRing: View {
    let remaining: TimeInterval

    var color: Color { remaining <= 0 ? .red : remaining <= 24 * 3600 ? .orange : .green }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 4)
            Circle().trim(from: 0, to: min(1, max(0, remaining / (7 * 86400))))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if remaining <= 0 {
                Image(systemName: "exclamationmark").font(.system(size: 13, weight: .bold)).foregroundStyle(color)
            } else {
                Text(remaining >= 86400 ? "\(Int(remaining / 86400)) j" : "\(Int(remaining / 3600)) h")
                    .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
            }
        }
        .frame(width: 38, height: 38)
        .accessibilityElement()
        .accessibilityLabel(remaining > 0 ? "Valable encore \(Format.duration(remaining))" : "Expirée")
    }
}

/// La vraie icône de l'appli, prise dans la dernière version signée ; un symbole en attendant.
struct AppIconView: View {
    let app: SignedApp
    let installedAt: Date?
    var size: CGFloat = 58
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(.primary.opacity(0.1)) }
            } else {
                Badge(symbol: app.kind == .project ? "hammer.fill" : "shippingbox.fill", size: size)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        .task(id: installedAt) {
            let app = app
            // Pendant une compilation l'icône disparaît du dossier : on garde la dernière lue
            if let data = await Task.detached(operation: { AppIcons.data(for: app) }).value { image = NSImage(data: data) }
        }
    }
}

enum AppIcons {
    static func data(for app: SignedApp) -> Data? {
        let work = Store.buildsURL.appendingPathComponent(app.id.uuidString, isDirectory: true)
        let folders = [work.appendingPathComponent("Build/Products/\(app.configuration)-iphoneos"), work.appendingPathComponent("ipa/Payload")]
        return folders.lazy.compactMap { Builder.firstApp(in: $0) }.compactMap(largest).first
    }

    /// La plus grande image « AppIcon… » (ou celle que nomme l'Info.plist) à la racine de l'appli.
    static func largest(in app: URL) -> Data? {
        var prefixes = ["AppIcon"]
        if let d = try? Data(contentsOf: app.appendingPathComponent("Info.plist")),
           let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
           let primary = (p["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] { prefixes += files }
        let files = (try? FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
        return files.filter { f in f.pathExtension.lowercased() == "png" && prefixes.contains { f.lastPathComponent.hasPrefix($0) } }
            .compactMap { f -> (Int, Data)? in
                guard let d = try? Data(contentsOf: f), let rep = NSBitmapImageRep(data: d) else { return nil }
                return (rep.pixelsWide, d)
            }
            .max { $0.0 < $1.0 }?.1
    }
}
