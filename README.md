<div align="center">

# ✅ Mac Wi-Fi Signer

**Garde tes propres applis iPhone signées, toutes seules, par le Wi-Fi.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange?logo=swift)
[![Licence GPL-3.0](https://img.shields.io/badge/licence-GPL--3.0-blue)](LICENSE)

</div>

<p align="center"><img src="docs/capture.png" width="640" alt="Fenêtre de Mac Wi-Fi Signer"></p>

Avec un **compte Apple gratuit**, une appli que tu installes toi-même sur ton iPhone (depuis Xcode) ne
fonctionne que **7 jours**. Mac Wi-Fi Signer s'en occupe à ta place, comme AltStore, mais pour **tes**
applis et avec **ton** Xcode : tous les 3 jours (réglable), dès que l'iPhone est sur le même Wi-Fi que le Mac,
l'appli est signée de nouveau pour 7 jours et réinstallée. Les données de l'appli sur l'iPhone sont gardées.

| | |
|---|---|
| 🔨 **Projets Xcode** | Ajoute le `.xcodeproj` ou `.xcworkspace` de ton appli, choisis le schéma : c'est Xcode qui compile et renouvelle le profil (`-allowProvisioningUpdates`). |
| 📦 **Fichiers .ipa** | Re-signe un `.ipa` avec ton compte (un petit projet « coquille » fait créer le profil par Xcode). L'assistant lui donne un identifiant à toi. Les widgets et autres extensions sont signés et installés avec l'appli, comme les droits qu'un compte gratuit accepte (Santé, Maison). Si Apple refuse un widget (10 identifiants par semaine), l'appli s'installe sans lui. Si l'appli est déjà suivie depuis son projet Xcode, c'est le projet qui est installé : jamais deux fois la même appli. |
| 🔄 **Suivi GitHub** | Colle le lien GitHub d'une appli (dépôt public) : son dernier `.ipa` est installé, puis chaque nouvelle version arrive toute seule (vérifié toutes les 30 min, ou avec le bouton ↻). |
| 📶 **Par le Wi-Fi** | Installation avec `devicectl`, sans câble (après un premier jumelage par câble). Option « seulement par le Wi-Fi ». |
| 🆕 **Mises à jour** | Avec « git pull », chaque nouvelle version du code publiée sur GitHub est installée dans la demi-heure, sans attendre le renouvellement. |
| ⏰ **Automatique** | Un agent launchd vérifie toutes les 30 min et à l'ouverture de session. Réglable : re-signer tous les 1 à 6 jours (3 par défaut). |
| 📱 **Plusieurs appareils, plusieurs Mac** | Tous tes iPhone et iPad, ou ceux que tu choisis par appli. Installe-la sur chaque Mac (Mac mini, MacBook…) : celui qui est allumé et sur le Wi-Fi s'en charge. |
| 🔔 **Notifications** | Quand une appli est signée de nouveau, ou en cas de problème (avec l'explication en clair). |
| 🔒 **Rien à donner** | Aucun identifiant Apple n'est demandé : l'appli utilise le compte déjà connecté dans Xcode. |

## Installer

1. Télécharge `MacWiFiSigner-x.y.z-macOS-arm64.zip` depuis la [dernière version](../../releases/latest), ouvre-le et
   glisse **Mac Wi-Fi Signer** dans **Applications**.
2. Au premier lancement, macOS bloque l'appli (pas notarisée) : **Réglages Système → Confidentialité et sécurité →
   Ouvrir quand même**.

Ensuite elle se met à jour toute seule (menu Mac Wi-Fi Signer → Rechercher les mises à jour…).

## Premiers pas

Ouvre l'appli : l'**assistant** montre quoi faire, et chaque étape passe au vert toute seule.

1. **Xcode** : un bouton l'ouvre dans l'App Store s'il manque.
2. **Ton compte Apple** : connecte-le dans Xcode (un compte gratuit suffit). C'est la seule chose à saisir.
3. **Ton iPhone** : branche-le une fois, touche « Se fier à cet ordinateur » et active le mode développeur.
4. **L'appli** : colle son lien GitHub, ou glisse le `.ipa` reçu dans la fenêtre.

Le reste est automatique : identifiant, signature, installation, puis renouvellement par le Wi-Fi. Au premier
lancement, si l'iPhone refuse d'ouvrir l'appli : **Réglages › Général › VPN et gestion de l'appareil › Faire
confiance**.

## Ajouter une appli

Page **Applis**, bouton **+** en haut à droite. Tout est aussi expliqué dans la page **Aide**.

| Tu as… | Ce que tu fais | Mises à jour |
|---|---|---|
| 🔗 **Un lien GitHub** (le plus simple) | Colle l'adresse de la page (`github.com/auteur/appli`). L'auteur doit y publier un `.ipa`. | Toutes seules |
| 📦 **Un fichier `.ipa`** | Choisis le fichier. | Non, sauf si tu colles son lien GitHub dans **Modifier** |
| 🔨 **Un projet Xcode** | Choisis le `.xcodeproj` dans son dossier. | Toutes seules si le dossier a été récupéré avec `git clone` (pas en `.zip`) |

**Tous les combien ?** Signer est gratuit et chaque signature repart pour 7 jours. Tous les 3 jours laisse de la marge
si le Mac est éteint ; tous les jours marche aussi, mais l'appli se ferme à chaque réinstallation.

> Limites d'Apple pour un compte gratuit : 3 applis installées à la fois par appareil, 10 identifiants
> d'applis par semaine. Un compte payant (99 €/an) signe pour un an : l'appli marche aussi, elle aura juste
> moins souvent à travailler.

## Compiler

```sh
./build.sh          # dist/Mac Wi-Fi Signer.app
./install.sh        # et l'installe dans /Applications
Tests/run-unit.sh   # tests
```

## Licence

[GPL-3.0-or-later](LICENSE).
