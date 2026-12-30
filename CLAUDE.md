# Règles pour ce dépôt

## Identité git : ne jamais exposer d'adresse e-mail personnelle

Ce dépôt est public. Tous les commits doivent utiliser l'identité GitHub « noreply » :

```sh
git config user.name  "TmzVQS"
git config user.email "309474935+TmzVQS@users.noreply.github.com"
```

- Vérifier `git config user.email` avant de committer.
- Avant chaque `git push`, vérifier que `git log --format='%ae %ce'` ne montre que l'adresse noreply.

## L'appli

- SwiftPM, macOS 14+, SwiftUI. `./build.sh` → `dist/Mac Wi-Fi Signer.app` ; `./install.sh` l'installe ;
  `./release.sh X.Y.Z [notes.md]` publie (signée avec le certificat « TmzVQS Local Signing », comme les autres
  applis Mac de TmzVQS ; `SelfUpdate.swift` est le même fichier que dans MacSleep, Biblifilm…).
- Le binaire a deux modes : l'interface, et `--check` (une vérification sans fenêtre, lancée par l'agent
  launchd `~/Library/LaunchAgents/io.github.tmzvqs.macwifisigner.plist`, toutes les 30 min).
- Tout passe par les outils d'Apple : `xcodebuild -allowProvisioningUpdates` (profil renouvelé par Xcode
  avec le compte connecté dans Xcode), `xcrun devicectl` (appareils, installation par le Wi-Fi),
  `codesign`/`security` pour les .ipa. Aucun identifiant Apple n'est demandé ni stocké par l'appli.
- Données : `~/Library/Application Support/Mac Wi-Fi Signer/` (config.json, state.json, journal.txt, builds/).
- `.ipa` suivi sur GitHub (`GitHubIPA.swift`) : téléchargé dans `ipa/<id>.ipa` avec une fiche `.json` ; l'empreinte du fichier
  sert de version (un .ipa peut être remplacé dans une release sans changer de numéro).
- Habillage dans `Style.swift` : verre (`glassButton`, `glassPanel`) réservé aux commandes et au panneau d'état, avec repli
  avant macOS 26 ; contenu dans `.card()`. Une page = un cas de `Page` (ContentView).
- state.json est écrit par l'appli et par l'agent : toujours passer par `Store.mutateState`, jamais par une copie gardée.
- Versions suivies par appareil (`InstallRecord.version`) ; délais après échec dans `State.failed`.
- Tests : `Tests/run-unit.sh`.
- Xcode réutilise un profil tant qu'il est valide : recompiler ne prolonge rien. `ProfileCache.setAside` met le
  profil de côté avant un renouvellement (et le remet si la compilation échoue).
- Xcode garde les équipes d'un compte déconnecté (`IDEProvisioningTeamByIdentifier`) : se fier à
  `Identities.accountConnected()`.
- Mac verrouillé : Xcode 27 efface le compte si `-allowProvisioningUpdates` tourne. Passer par `Xcode.accountOptions()`.
