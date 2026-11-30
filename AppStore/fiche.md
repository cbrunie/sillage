# Sillage — fiche App Store Connect

Bundle ID : `fr.cbrunie.sillage` (iPhone).
Langue principale : Anglais (UK), français en seconde langue, comme Platine.

## English (UK) — langue principale de la fiche

- **Name** : `Sillage` (si pris : `Sillage — Ride, Run, Dive`)
- **Subtitle** (30 max) : `Your devices. Your data.`

**Promotional Text** (170 max)
```
Your bike computer, watch and dive computer, straight to your iPhone over Bluetooth. No account, no cloud: your rides, runs and dives stay with you.
```

**Description**
```
Sillage talks directly to your sports devices over Bluetooth, with no account and no cloud. Your activities come to your iPhone and stay there.

YOUR DEVICES
• iGPSport bike computers (BSC, iGS, BiNavi): sync rides, change the computer's settings, pair speed, cadence and heart-rate sensors
• Garmin watches and bike computers (Forerunner, Edge, fēnix, Venu, Instinct…): sync activities
• Shearwater dive computers (Peregrine, Perdix, Petrel, Teric…): your dive log, profile and gases
• Pull to sync, battery and status at a glance

YOUR ACTIVITIES
• Map of your route, distance, speed, elevation, heart rate, power, cadence, calories
• Dive profile, temperature, gases
• Filter by sport, search, share any activity as a standard FIT file

PLAN AHEAD
• Import GPX routes and send them to your bike computer or watch
• Build structured workouts (warm-up, intervals, targets in heart rate, pace or power) and send them to your Garmin

OPTIONAL INTEGRATIONS
• Apple Health: copy your workouts and routes
• Strava and intervals.icu: upload your activities, import routes and planned workouts
Off by default: nothing leaves your iPhone unless you turn them on.

Sillage is open source. It collects no data.
```

**Keywords** (100 max)
```
garmin,igpsport,shearwater,bike computer,dive log,fit,gpx,bluetooth,cycling,running,diving,privacy
```

**What's New**
```
First release of Sillage.
```

- **Copyright** : `2026 cbrunie`
- **Support URL** : `https://github.com/cbrunie/sillage/issues`
- **Marketing URL** : `https://github.com/cbrunie/sillage`
- **Privacy Policy URL** : `https://github.com/cbrunie/sillage/blob/main/AppStore/privacy.md`

## Informations de l'app (version française)

- **Nom** (30 max) : `Sillage`
- **Sous-titre** (30 max) : `Tes appareils. Tes données.`
- **Catégorie principale** : Forme et santé
- **Catégorie secondaire** : Sports
- **Prix** : Gratuit

## Texte promotionnel (170 max)

```
Ton compteur vélo, ta montre et ton ordinateur de plongée, directement sur ton iPhone en Bluetooth. Sans compte ni cloud : tes sorties restent chez toi.
```

## Description (4000 max)

```
Sillage parle directement à tes appareils de sport en Bluetooth, sans compte et sans cloud. Tes activités arrivent sur ton iPhone et y restent.

TES APPAREILS
• Compteurs vélo iGPSport (BSC, iGS, BiNavi) : synchro des sorties, réglages du compteur, appairage des capteurs de vitesse, de cadence et de fréquence cardiaque
• Montres et compteurs Garmin (Forerunner, Edge, fēnix, Venu, Instinct…) : synchro des activités
• Ordinateurs de plongée Shearwater (Peregrine, Perdix, Petrel, Teric…) : carnet de plongée, profil, gaz
• Tire pour synchroniser, batterie et état d'un coup d'œil

TES ACTIVITÉS
• Carte du parcours, distance, vitesse, dénivelé, cardio, puissance, cadence, calories
• Profil de plongée, température, gaz
• Filtres par sport, recherche, partage de chaque activité en fichier FIT standard

PLANIFIER
• Importe des parcours GPX et envoie-les sur ton compteur ou ta montre
• Crée des entraînements structurés (échauffement, fractionné, cibles de cardio, d'allure ou de puissance) et envoie-les sur ta Garmin

INTÉGRATIONS FACULTATIVES
• Apple Santé : copie de tes séances et de tes parcours
• Strava et intervals.icu : envoi de tes activités, import d'itinéraires et d'entraînements prévus
Désactivées par défaut : rien ne quitte ton iPhone sans ton accord.

Sillage est open source. Il ne collecte aucune donnée.
```

## Mots-clés (100 max, sans espaces après les virgules)

```
garmin,igpsport,shearwater,compteur vélo,plongée,fit,gpx,bluetooth,vélo,course,carnet,sans cloud
```

## Nouveautés de cette version

```
Première version de Sillage.
```

## Informations pour la vérification (App Review)

- **Connexion requise** : Non
- **Notes** (en anglais) :

```
Sillage connects over Bluetooth to the user's own sports devices (iGPSport and Garmin bike computers and watches, Shearwater dive computers). There is no account and no server run by us.

To review the app without hardware, use the built-in demo mode:
1. Open the "Réglages" (Settings) tab.
2. In the "Dev" section, turn on "Démo".
The Activities, Devices and Planning tabs then show sample devices (iGPSport, Garmin, Shearwater) with real sample activities, settings, sensors, routes and workouts. Sending a route or a workout to a demo device is simulated. Alternatively, on a fresh install the empty Devices tab offers "Voir une démo".

Bluetooth: used only to talk to the user's devices (background mode "bluetooth-central" keeps the connection to sync when the device turns on).
HealthKit: optional, off by default (Settings > Intégrations > Apple Santé). The app only writes workouts, routes, distance, energy and heart rate; it reads nothing.
Strava and intervals.icu: optional; the user enters their own API credentials. Nothing is sent anywhere unless the user connects these services.
```

- **Contact** : ton nom, téléphone, e-mail.

## Confidentialité de l'app (App Privacy)

- « Collectez-vous des données à partir de cette app ? » → **Non, nous ne collectons pas de données**.
  Justification : aucune analytics, aucun SDK, aucun serveur à nous ; les intégrations envoient les données
  directement de l'iPhone vers le service choisi par l'utilisateur, pas vers le développeur.

## Classification par âge

« Aucun » partout. Résultat attendu : 4+.

## Chiffrement (export)

Réglé dans `iOS/Info.plist` (`ITSAppUsesNonExemptEncryption = NO` : seulement le HTTPS du système).

## Captures d'écran

Dossier `AppStore/screenshots/iphone-6.9/` : 1320 × 2868 (iPhone 17 Pro Max), servent aussi pour les tailles plus
petites. Prises en mode démo avec `-sillageScreenshots` (masque la pastille « Démo ») et une barre d'état à 9:41.

1. Activités · 2. Une sortie vélo · 3. Une plongée · 4. Appareils · 5. Un compteur · 6. Ses capteurs ·
7. Planifier · 8. Un parcours
