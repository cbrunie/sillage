# Sillage

Application iOS native (SwiftUI) qui parle directement à tes appareils de sport en Bluetooth :
compteurs vélo, montres et ordinateurs de plongée. Sans compte, sans cloud : tes activités restent sur ton iPhone.

- **iGPSport** (BSC, iGS, BiNavi) : synchro des sorties, réglages du compteur, capteurs, envoi de parcours.
- **Garmin** (Forerunner, Edge, fēnix, Venu, Instinct…) : synchro des activités, envoi de parcours et d'entraînements.
- **Shearwater** (Peregrine, Perdix, Petrel, Teric…) : carnet de plongée, profil, gaz.
- Activités : carte, graphiques, filtres par sport, recherche. Planification : parcours GPX, entraînements structurés.
- Intégrations facultatives : Apple Santé, Strava, intervals.icu. Mode démo intégré (Réglages › Dev).

iOS 26+, Swift 6, aucune dépendance.

## Organisation

Dossiers synchronisés avec le `.xcodeproj` (un fichier ajouté est compilé sans toucher au projet) :

- `Shared/` : protocoles des appareils (`Protocols/`), appareils (`Devices/`), lecture des FIT (`Activities/`),
  planification (`Plans/`), intégrations (`Integrations/`), assets.
- `iOS/` : l'interface ; `iOS/Wake.metal` anime l'écran d'ouverture.
- `Design/` : le visuel de l'icône et `MakeIcon.swift`, qui en tire l'icône et les images de l'ouverture.
- `AppStore/` : fiche App Store et politique de confidentialité.

Compiler pour le simulateur :

    xcodebuild -project Sillage.xcodeproj -scheme Sillage \
      -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

En debug, l'app vérifie au lancement ses encodeurs et décodeurs (trames iGPSport, GFDI Garmin, Shearwater, FIT)
sur des vecteurs réels. `-sillageAutotest` enchaîne réglages, capteurs et synchro dès qu'un compteur iGPSport
se connecte ; le journal Bluetooth est dans `Documents/Journal.log`.

## Licence et crédits

Sillage est distribué sous **GNU AGPL v3** (voir `LICENSE`), parce qu'il reprend des protocoles et de la logique de :

- [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) (AGPL-3.0) : iGPSport, Garmin GFDI, envoi de
  fichiers FIT, conversion GPX vers parcours FIT.
- [libdivecomputer](https://github.com/libdivecomputer/libdivecomputer) (LGPL-2.1) : protocole et format des
  plongées Shearwater.

Les marques et logos (iGPSport, Garmin, Shearwater, Strava, Komoot, intervals.icu) appartiennent à leurs
propriétaires ; Sillage n'est affilié à aucun d'eux.
