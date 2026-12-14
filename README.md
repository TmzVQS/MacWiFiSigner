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
applis et avec **ton** Xcode : au 6e jour, dès que l'iPhone est sur le même Wi-Fi que le Mac, l'appli est
reconstruite, signée de nouveau et réinstallée. Les données de l'appli sur l'iPhone sont gardées.

| | |
|---|---|
| 🔨 **Projets Xcode** | Ajoute le `.xcodeproj` ou `.xcworkspace` de ton appli, choisis le schéma : c'est Xcode qui compile et renouvelle le profil (`-allowProvisioningUpdates`). |
| 📦 **Fichiers .ipa** | Re-signe un `.ipa` avec ton compte (un petit projet « coquille » fait créer le profil par Xcode). Identifiant de bundle modifiable, extensions retirées. |
| 📶 **Par le Wi-Fi** | Installation avec `devicectl`, sans câble (après un premier jumelage par câble). Option « seulement par le Wi-Fi ». |
| 🆕 **Mises à jour** | Avec « git pull », chaque nouvelle version du code publiée sur GitHub est installée dans la demi-heure, sans attendre le renouvellement. |
| ⏰ **Automatique** | Un agent launchd vérifie toutes les 30 min et à l'ouverture de session. Réglable : re-signer quand il reste moins de 6 h à 6 jours (24 h par défaut). |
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

1. **Xcode** installé, avec ton identifiant Apple dans **Xcode › Réglages › Comptes** (un compte gratuit suffit).
2. **Branche l'iPhone une fois** par câble : « Se fier à cet ordinateur », puis sur l'iPhone **Réglages ›
   Confidentialité et sécurité › Mode développeur**.
3. Dans **Xcode › Window › Devices and Simulators**, choisis l'iPhone et coche **Connect via network**. Tu peux
   débrancher.
4. Dans Mac Wi-Fi Signer : **Ajouter un projet Xcode…** (ou un .ipa), puis **Signer maintenant** pour la
   première installation.
5. Active **Signer automatiquement**. C'est tout.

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
