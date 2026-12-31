import SwiftUI

/// L'onglet « Aide » : tout ce qu'il faut savoir, sans rien connaître à la signature des applis.
struct HelpTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Topic("À quoi sert cette appli ?", "questionmark", .blue) {
                    Text("Apple laisse installer une appli hors de l'App Store, mais avec un compte gratuit elle s'arrête au bout de 7 jours. Mac Wi-Fi Signer la réinstalle avant, tout seul, par le Wi-Fi. Tes données dans l'appli sont gardées.")
                }
                Topic("La première fois", "wand.and.stars", .purple) {
                    Text("La page « Assistant » te guide : installer Xcode, connecter ton compte Apple, brancher l'iPhone ou l'iPad une fois. Chaque étape passe au vert toute seule.")
                    Button("Ouvrir l'assistant") { model.tab = 4 }.glassButton()
                }
                Topic("Ajouter une appli", "plus", .green) {
                    Text("Page « Applis », bouton **+** en haut à droite. Il y a trois façons :")
                    Way("link", "Un lien GitHub, le plus simple",
                        "GitHub est le site où beaucoup d'auteurs publient leurs applis. Copie l'adresse de la page de l'appli (github.com/auteur/appli) et colle-la. L'appli s'installe, puis se met à jour toute seule. Il faut que l'auteur y publie un fichier .ipa.")
                    Way("shippingbox.fill", "Un fichier .ipa",
                        "Le fichier d'une appli iPhone ou iPad, que quelqu'un t'a envoyé ou que tu as téléchargé. Il ne se met pas à jour tout seul, sauf si tu ajoutes son lien GitHub dans « Modifier ».")
                    Way("hammer.fill", "Un projet Xcode",
                        "Le code d'une appli, dans un dossier de ce Mac. Si ce dossier a été récupéré sur GitHub avec git, les nouvelles versions du code arrivent toutes seules. Rien à coller : l'adresse est déjà dans le dossier. Un dossier téléchargé en .zip ne se met pas à jour.")
                }
                Topic("Et après ?", "checkmark", .teal) {
                    Text("Rien à faire. Laisse ce Mac allumé, session ouverte, et l'iPhone ou l'iPad sur le même Wi-Fi de temps en temps. Sur la page « Applis », « Automatique » doit être activé.")
                }
                Topic("Les boutons de la page « Applis »", "cursorarrow.click", .indigo) {
                    Text("**Signer maintenant** : réinstalle l'appli tout de suite, pour 7 jours de plus.")
                    Text("**\(Image(systemName: "signature")) Tout signer maintenant** : fait la même chose pour toutes les applis, sauf celles en pause. Ça peut prendre plusieurs minutes.")
                    Text("**\(Image(systemName: "arrow.clockwise")) Chercher les mises à jour** : cherche les nouvelles versions de toutes les applis et les installe s'il y en a.")
                    Text("**Modifier** : change le nom, les appareils ou les mises à jour.")
                    Text("**\(Image(systemName: "ellipsis"))** puis « Retirer » : arrête de s'occuper de l'appli. Elle reste sur l'appareil jusqu'à la fin de ses 7 jours.")
                }
                Topic("Si ça ne marche pas", "wrench.and.screwdriver.fill", .orange) {
                    Text("**L'appli refuse de s'ouvrir** : sur l'iPhone, Réglages › Général › VPN et gestion de l'appareil, touche ton compte Apple, puis « Faire confiance ».")
                    Text("**Appareil injoignable** : déverrouille-le et mets-le sur le même Wi-Fi que ce Mac, ou branche-le.")
                    Text("**« Mac verrouillé »** : déverrouille ce Mac quelques minutes, la signature se fera ensuite.")
                    Text("**Limite d'Apple** : avec un compte gratuit, 3 applis au maximum par appareil. Supprimes-en une pour en ajouter une autre.")
                    Text("**Autre chose** : la page « Journal » dit ce qui s'est passé.")
                }
            }
            .page()
        }
    }
}

private struct Topic<Content: View>: View {
    let title: String, symbol: String, color: Color
    @ViewBuilder let content: Content
    init(_ title: String, _ symbol: String, _ color: Color = .accentColor, @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.color = color; self.content = content()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Badge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content.fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .card()
    }
}

private struct Way: View {
    let symbol: String, title: String, text: String
    init(_ symbol: String, _ title: String, _ text: String) { self.symbol = symbol; self.title = title; self.text = text }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
