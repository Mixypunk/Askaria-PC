# Askaria PC (Windows)

Client desktop Windows de votre serveur **Askaria** : bibliothèque musicale
locale, streaming (avec choix de qualité), lecture hors-ligne, pochettes,
paroles synchronisées et pilotage à distance Askaria Connect.

> Dépôt : `Askaria_PC` · Stack : Flutter Desktop (Windows), `just_audio` +
> `just_audio_windows`, `window_manager`, `provider`, `nsd`.

---

## Fonctionnalités

- **Bibliothèque** : titres (pagination complète), albums, artistes, genres,
  décennies, favoris, playlists, historique « Écoutés récemment ».
- **Streaming de qualité** : Économique 128 kbps, Standard 192 kbps, Haute
  qualité 320 kbps et **Lossless** (fichier original, `bitrate=0`) ; mode
  « Qualité auto » selon le réseau (Wi-Fi/Ethernet → 320, données mobiles →
  192, hors ligne → 128). Changer la qualité reconstruit la file à chaud sans
  perdre la position.
- **Hors-ligne** : téléchargement de titres ou de playlists entières avec
  reprise `Range` sur `.part`, progression, annulation, contrôle de l'espace
  disque libre, écran « Hors-ligne » dédié (espace occupé, suppression,
  lecture locale). Un badge « Lecture locale » s'affiche dans la barre de
  lecture. Les fichiers sont stockés dans le dossier de données de
  l'application (`%APPDATA%`, sous-dossier `offline`) et non dans `Documents`
  (protégé par Windows Defender « Contrôle des dossiers protégés ») ; un
  ancien dossier `Documents\offline` est migré automatiquement.
- **État réseau** : sonde `/ping` toutes les 30 s + retour au premier plan ;
  bannière « Serveur hors ligne » et repli sur le cache JSON des requêtes GET
  (bibliothèque, favoris, playlists…).
- **Compte** : connexion par identifiants (sans saisir l'adresse du serveur)
  ou **connexion rapide** par code à 6 chiffres / QR code validé dans l'app
  mobile (même flux que la connexion TV : `/auth/tv/code` puis
  `/auth/tv/poll`), appairage mobile par QR (`/auth/pair/code`) dans les
  réglages, **récupération de compte** par e-mail (email → code → nouveau mot
  de passe) directement dans l'application.
- **Apparence** : thème sombre, clair ou système (persisté), palette dynamique
  inspirée du web.
- **Askaria Connect** : découverte mDNS `_askaria._tcp`, connexion WebSocket
  et envoi des commandes de lecture à un appareil Askaria.
- **Mises à jour** : vérification des releases GitHub (`Mixypunk/Askaria-PC`),
  téléchargement de l'installeur avec validation HTTPS / domaine GitHub /
  taille / en-tête PE `MZ` / **empreinte SHA-256**, puis lancement silencieux
  de l'installeur.

---

## Prérequis (build depuis les sources)

- **Windows 10 / 11 x64**.
- **Flutter** (canal `stable`, avec le support desktop activé) :
  ```powershell
  flutter config --enable-windows-desktop
  flutter doctor
  ```
- **Visual Studio 2022** avec la charge de travail
  « Développement Desktop en C++ » (MSVC, Windows SDK).
- **Inno Setup 6** (`iscc.exe`) uniquement pour générer l'installeur.

---

## Développement

```powershell
flutter pub get
flutter run -d windows
```

Analyse statique et tests unitaires :

```powershell
flutter analyze --no-fatal-infos
flutter test
```

---

## Build de l'application puis de l'installeur

```powershell
flutter build windows --release
```

La sortie se trouve dans
`build\windows\x64\runner\Release\askaria_desktop.exe` (accompagné des DLL et
du dossier `data\`).

Pour générer l'installeur Inno Setup :

```powershell
iscc windows\installer.iss
```

L'installeur est produit dans `build\windows\installer\Askaria-Setup.exe`
(installation par utilisateur/machine, raccourci menu Démarrer et raccourci
Bureau optionnel).

---

## Intégration continue et release (GitHub Actions)

Le workflow `.github/workflows/build_release.yml` s'exécute à chaque push sur
`main` (ou manuellement) et :

1. génère la version `1.0.<numéro de run>` et met à jour `pubspec.yaml` et
   `windows/installer.iss` ;
2. lance `flutter analyze --no-fatal-infos` puis `flutter test` ;
3. compile l'application Windows et l'installeur Inno Setup ;
4. calcule l'empreinte `Askaria-Setup.exe.sha256` ;
5. crée le tag `v<version>` et publie la release GitHub avec l'installeur et
   son fichier `.sha256`.

### Auto-update et vérification SHA-256

Au démarrage (après 3 s) et depuis **Paramètres → Application**, l'application
interroge l'API GitHub `releases/latest`. Si la version publiée est plus
récente que la version locale :

- l'URL de l'installeur doit être en **HTTPS** sur un domaine GitHub
  (`github.com`, `*.github.com`, `objects.githubusercontent.com`,
  `release-assets.githubusercontent.com`) ;
- l'empreinte SHA-256 est lue dans le champ `digest` de l'asset (ou, à
  défaut, dans le fichier `Askaria-Setup.exe.sha256` joint à la release) ;
- après téléchargement, l'application vérifie la taille minimale (1 Mo),
  calcule le SHA-256 (refus si absent ou différent), contrôle l'en-tête PE
  `MZ`, puis lance un script batch qui démarre l'installeur
  (`/SILENT /FORCECLOSEAPPLICATIONS`) et ferme l'application.

---

## Signature de l'installeur (SmartScreen)

L'installeur n'est pas signé numériquement. Au premier lancement, Windows
SmartScreen peut afficher l'avertissement « Windows a protégé votre
ordinateur » : cliquez sur **Informations complémentaires** puis **Exécuter
quand même**.

Pour supprimer cet avertissement, il faut un certificat de signature de code
(OV/EV, ex. Azure Trusted Signing ou un HSM) puis signer `Askaria-Setup.exe`
avec `signtool.exe` (et idéalement `askaria_desktop.exe`) dans le workflow
avant la publication. Les étapes sont prévues pour être ajoutées dans le job
de release dès qu'un certificat est disponible.

---

## Utilisation et raccourcis

- **Espace** : lecture / pause (quand la fenêtre de l'application a le focus).
- **Touches multimédias (SMTC)** : `smtc_windows` est déclaré dans
  `pubspec.yaml` ; l'intégration complète (Play/Pause/Suivant/Précédent dans
  le centre de médias Windows) fait partie de la recette desktop manuelle
  ci-dessous.
- **Paroles flottantes** : cliquez sur la pochette dans la barre de lecture
  (ou l'icône paroles) pour afficher/masquer l'overlay paroles synchronisées.
- **Barre de lecture** : défilement de la position, volume, mode de répétition
  (off / tout / un titre), lecture aléatoire, file d'attente, favoris.
- **Télécharger hors-ligne** : clic droit sur un titre (menu contextuel →
  « Télécharger ») ou bouton « Télécharger » dans une playlist. Suivi de la
  progression et annulation depuis l'écran **Hors-ligne**.
- **Connexion rapide** : à l'ouverture, l'écran de connexion affiche un code
  à 6 chiffres et un QR code. Dans l'app mobile Askaria : **Paramètres →
  Connecter la TV**, puis saisissez le code ou scannez le QR code. Le code
  expire au bout de 5 minutes (« Nouveau code » pour le régénérer). L'onglet
  **Mot de passe** permet aussi de se connecter avec nom d'utilisateur et mot
  de passe, sans demander l'adresse du serveur (modifiable dans **Paramètres
  → Connexion au serveur** une fois connecté).
- **Récupération de compte** : lien « Identifiants oubliés ? » sur l'écran de
  connexion, puis e-mail → code reçu → nouveau mot de passe.

---

## Recette desktop (manuelle)

À dérouler après un build Windows avant de publier une release :

- [ ] **SMTC** : lancer un titre, vérifier que les touches média
      Play/Pause/Suivant/Précédent du clavier pilotent la lecture et que le
      centre de médias Windows affiche titre, artiste et pochette.
- [ ] **Barre de lecture** : seek sur la waveform, volume, répétition, aléa,
      file d'attente, favoris ; badge « Lecture locale » sur un titre hors-ligne.
- [ ] **Paroles flottantes** : affichage/masquage de l'overlay, synchro sur un
      titre dont les paroles sont synchronisées.
- [ ] **Askaria Connect** : découverte mDNS (`_askaria._tcp`), connexion à un
      appareil du réseau, envoi de Play/Pause/Suivant/Précédent.
- [ ] **Appairage** : connexion rapide par code à 6 chiffres / QR code
      (validée dans l'app mobile via « Connecter la TV »), et appairage par
      QR code dans les réglages (`/auth/pair/code`).
- [ ] **Multi-écrans / DPI** : déplacer la fenêtre entre deux écrans, tester
      100 %, 125 %, 150 % et 200 %, redimensionner jusqu'à la taille minimale.
- [ ] **Mise à jour N → N+1** : publier une release `vN+1` avec
      `Askaria-Setup.exe` et `Askaria-Setup.exe.sha256`, lancer l'application en
      version `N`, accepter la mise à jour, vérifier la vérification SHA-256,
      l'installation silencieuse et la relance en version `N+1`.
- [ ] **Hors-ligne** : couper le réseau, vérifier la bannière « Serveur hors
      ligne », la lecture depuis la bibliothèque locale et le téléchargement
      repris via `Range`.

---

## Dépannage

| Problème | Piste |
|---|---|
| « Serveur injoignable » | Vérifiez l'URL dans **Paramètres → Connexion au serveur** (`https://…`, sans `/` final), le pare-feu et que `/ping` répond dans un navigateur. |
| Lecture qui ne démarre pas | Le compte doit avoir `can_download` ou une session valide ; vérifiez que le serveur accepte `/file/{hash}/legacy` et le jeton média `/auth/stream-token`. |
| Téléchargement refusé | Le compte n'a pas la permission de téléchargement (`can_download`), ou l'espace disque libre est insuffisant (marge de sécurité de 20 Mo). En cas d'échec d'écriture (« Écriture hors-ligne impossible »), vérifiez l'accès en écriture au dossier `%APPDATA%` : les téléchargements ne sont plus écrits dans `Documents`. |
| Téléchargement interrompu | Relancez le téléchargement : le fichier `.part` est repris via `Range` (supprimé après 7 jours s'il est abandonné). |
| Avertissement SmartScreen | Voir la section « Signature de l'installeur ». |
| Mise à jour refusée | Vérifiez que la release contient `Askaria-Setup.exe` et son `.sha256` (ou le `digest` GitHub). |
| Analyse / build Windows | `flutter doctor -v`, supprimez `.dart_tool` et `build/`, relancez `flutter pub get`. |

---

## Structure du projet

```
lib/
  main.dart                     Point d'entrée, palette Sp, thèmes, routes
  core/
    models/                     Song, Album, Artist, Playlist
    providers/                  PlayerProvider, DownloadsProvider, Connect…
    services/                   API, cache JSON, qualité réseau, état serveur,
                                thème, récupération, téléchargements, update
    widgets/                    ThemeRebuilder, SongTile, WaveformSeekbar
  desktop/
    app_desktop.dart            Fenêtre principale, navigation, overlay paroles
    login_desktop.dart          Connexion rapide (code/QR) ou mot de passe
    account_recovery_screen.dart
    components/                 Sidebar, PlayerBar, SongTable, Toasts, Dialogs
    pages/                      Accueil, Recherche, Titres, Albums, Artistes,
                                Genres, Décennies, Favoris, Hors-ligne,
                                Playlists, Écoutés récemment, Profil, Réglages
test/                           Tests unitaires (modèles, API, parseur,
                                qualité, mise à jour)
windows/                        Runner C++ et script Inno Setup (installer.iss)
```
