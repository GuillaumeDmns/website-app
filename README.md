# App mobilité Île-de-France (Flutter)

Android, iOS, macOS, web et desktop (Linux, Windows). Architecture et conventions : `CLAUDE.md`.

## Deux environnements qui ne se mélangent pas

| | Dev (chez toi) | Prod |
|---|---|---|
| Backend | `website-back` lancé sur ta machine (`./mvnw spring-boot:run`) : `http://localhost:8080`, base PostgreSQL locale | `https://guillaumedamiens.com` (VPS, base sur le VPS) |
| App Android | **Nav' Dev**, `com.guillaumedamiens.app.dev`, icône orange « DEV » | **Nav'**, `com.guillaumedamiens.app` (Google Play) ; **Nav' Beta**, `com.guillaumedamiens.app.beta`, icône verte « BETA » (build de ta machine, installé avec adb) |
| App iOS / macOS | **Nav' Dev**, `com.guillaumedamiens.app.dev` (schéma Xcode `dev`) | **Nav'**, `com.guillaumedamiens.app` (schéma `prod`) |
| Web | `http://localhost:5000` | `https://app.guillaumedamiens.com` |
| Repère | bandeau « DEV » en haut à droite | aucun (bandeau vert « BETA » pour la bêta) |

Les trois apps Android s'installent côte à côte. La bêta sert à essayer sur les vraies données un build pas encore publié, sans toucher à l'app du Play Store (sans App Links : les liens partagés ouvrent l'app du Play Store). Une build de dev garde ses jetons et ses données à part (clés préfixées `dev.` sur desktop, autre app sur Android, autre site sur le web).

## Développer

En dev, l'app appelle toujours `http://localhost:8080`. `flutter run` sans option lance l'app de dev (`default-flavor: dev`).

```bash
flutter run -d <device>                      # Android (téléphone ou émulateur), après adb reverse ci-dessous
flutter run -d chrome --web-port 5000
flutter run -d linux
flutter run -d macos
flutter run -d <simulateur iOS>              # le simulateur atteint localhost:8080 du Mac
```

Sur un iPhone branché, `localhost` est le téléphone : `flutter run -d <iphone> --dart-define=API_BASE_URL=http://<ip-du-mac>:8080`. Le premier lancement iOS/macOS fait `pod install` ; Xcode signe avec l'équipe `L846MR2M2R` (signature automatique, à accepter une fois dans Xcode).

Sur un téléphone ou un émulateur Android, `localhost` est l'appareil lui-même : rediriger le port vers ta machine (à refaire à chaque branchement) :

```bash
adb reverse tcp:8080 tcp:8080
```

## Tests

```bash
flutter test                                 # unitaires, widgets et parcours complets de l'app, une dizaine de secondes
flutter test integration_test -d linux       # la vraie app Linux (ouvre une fenêtre)
```

Aucun test n'appelle le backend : un faux backend répond à la place de l'API (voir `test/support/`).

## CI

- Chaque pull request et chaque push sur `master` : check « Test » (analyse, tests, tests d'intégration de l'app Linux sous écran virtuel) et check « Build » (builds de prod : web, APK Android en artefact). Les deux doivent passer pour fusionner dans `master` : sur GitHub, *Settings → Rules → Rulesets → New branch ruleset*, cible *Default branch*, cocher *Require a pull request before merging*, *Require status checks to pass* (« Test » et « Build », visibles après un premier passage) et *Block force pushes*.
- Tag `v*` (ou lancement à la main sur un tag) : l'app web de prod est publiée dans la release GitHub du tag, puis le VPS la télécharge (`/var/www/guillaumedamiens-app`, lien `current`). Secrets GitHub du dépôt : `DEPLOY_HOST`, `DEPLOY_PORT`, `DEPLOY_SSH_KEY`, `DEPLOY_KNOWN_HOSTS`, les mêmes que ceux de `website-back`.
- Tag `v*` aussi (`release.yml`) : les apps de prod sont construites et attachées à la même release GitHub (Android, Linux, Windows, voir « Installer une release »). L'APK n'est publié que s'il est signé avec la clé de release, donnée par quatre secrets du dépôt : `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` (les valeurs de `android/key.properties` ; sans eux, la clé de debug du runner change à chaque build et l'APK ne pourrait jamais être mis à jour). Une pull request qui touche `release.yml` le lance à blanc : mêmes builds, gardés 7 jours en artefacts du run, rien de publié.

```bash
base64 -w0 <le keystore> | gh secret set ANDROID_KEYSTORE_BASE64
gh secret set ANDROID_KEYSTORE_PASSWORD      # puis ANDROID_KEY_ALIAS et ANDROID_KEY_PASSWORD : la valeur est demandée
```

- Tag `v*` encore : l'App Bundle de prod (signé avec la même clé, la clé d'importation de Play App Signing) est publié sur Google Play en **production**, pour tout le monde : envoyé à l'examen de Google, puis déployé à 100 % dès qu'il est accepté (pas de déploiement progressif ; les testeurs le reçoivent aussi). Pour arrêter une version déjà acceptée : Play Console, *Production → Releases → Interrompre le déploiement*. Le `versionCode` vient du tag (`tool/version.sh`) : un nouveau tag donne toujours une version plus haute, et relancer le job sur un tag déjà envoyé échoue à cette étape (Google Play refuse un `versionCode` déjà reçu). Sans le secret `PLAY_SERVICE_ACCOUNT_JSON`, rien n'est envoyé (avertissement dans le run). Mise en place, une fois :
  1. L'app existe dans la Play Console avec une première version importée à la main (l'API ne sait pas faire la toute première).
  2. Google Cloud : activer la *Google Play Android Developer API*, créer un compte de service (sans rôle IAM), puis une clé JSON.
  3. Play Console, *Utilisateurs et autorisations → Inviter un utilisateur* : l'adresse du compte de service, limitée à l'app Nav', avec *Publier des versions en production, exclure des appareils et utiliser Play App Signing* (et *Publier des versions sur les canaux de test*).
  4. Le secret du dépôt, puis supprimer le fichier JSON de la machine :

```bash
gh secret set PLAY_SERVICE_ACCOUNT_JSON < <la clé JSON>
```

### Publier une version

Un tag annoté sur `master` à jour : son message est la note de version que lisent les utilisateurs (« Nouveautés » fr-FR de Google Play, haut de la release GitHub), donc en français et sans jargon, 500 caractères au plus (`tool/release-notes.sh`, qui fait échouer la release au-delà). Un tag sans message donne « Corrections et améliorations. ».

```bash
git tag -a v0.17.0 -m "• Raccourcis Domicile et Travail en appui long sur l'icône
• Notifications de trajet plus claires"
git push origin v0.17.0
```


## Builds de production

```bash
tool/build.sh appbundle --flavor prod        # Google Play (versionné depuis git)
tool/build.sh apk --flavor beta              # bêta, puis adb install -r build/app/outputs/flutter-apk/app-beta-release.apk
flutter build web --dart-define=APP_ENV=prod --no-web-resources-cdn   # CanvasKit servi par nous, pas par Google
flutter build linux --flavor prod --dart-define=APP_ENV=prod
```

Les variantes `prod` et `beta` (ou `APP_ENV=prod`) ne connaissent que `guillaumedamiens.com`.

## Installer une release

Chaque tag `vX.Y.Z` a sa [release GitHub](https://github.com/GuillaumeDmns/website-app/releases) avec les apps de prod. Rien pour iOS et macOS : sans compte Apple Developer payant, leurs builds ne peuvent pas être signés pour d'autres appareils.

| Fichier | Installation |
|---|---|
| `android-<tag>.apk` | L'ouvrir sur le téléphone et autoriser l'installation depuis cette source. |
| `linux-x64-<tag>.tar.gz` | Décompresser, lancer `website_app/website_app` (GTK 3 et libsecret, présents sur les bureaux courants). Au lancement, l'app s'ajoute à la liste des applications avec son icône (`~/.local/share/applications/com.guillaumedamiens.app.desktop`, mis à jour si le dossier est déplacé) : l'épingler au dock depuis là. Supprimer le dossier de l'app l'en retire (ce fichier peut ensuite être supprimé). |
| `windows-x64-<tag>.zip` | Décompresser, lancer `website_app.exe` ; SmartScreen prévient que l'éditeur est inconnu (*Informations complémentaires → Exécuter quand même*). |

Le build Windows n'est vérifié que par la CI (compilation) : personne ne l'a essayé sur une vraie machine.
