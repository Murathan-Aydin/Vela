# Vela

Navigateur macOS perso : l'interface façon Arc, le moteur de Safari (WebKit).
Recherche Google, onglets verticaux, espaces, onglets épinglés, barre de commande ⌘T,
et mise en veille automatique des onglets inactifs pour économiser la batterie.

## Lancer

```bash
brew install xcodegen
cd Vela
xcodegen generate
open Vela.xcodeproj
```

Dans Xcode, lance la cible **Vela** (⌘R). L'app est signée avec le certificat « Apple Development » gratuit (voir `project.yml`).

Pour l'installer dans Applications :

```bash
xcodebuild -project Vela.xcodeproj -scheme Vela -configuration Release -derivedDataPath build.noindex build
ditto build.noindex/Build/Products/Release/Vela.app /Applications/Vela.app
```

Au premier lancement, Vela reprend les données de l'ancien nom (Nav) : voir `Sources/Model/Migration.swift`.
Pour l'avoir hors de Xcode : *Product > Archive*, ou copie `Vela.app` depuis le dossier Products dans /Applications.

## Raccourcis

| Raccourci | Action |
|---|---|
| ⌘T | Barre de commande (nouvel onglet) |
| ⌘L | Modifier l'adresse de l'onglet |
| ⌘W / ⇧⌘T | Fermer / rouvrir l'onglet |
| ⌘S | Mode compact : barre masquée, elle apparaît quand la souris touche le bord |
| ⌥⌘S | Barre étendue / réduite aux icônes |
| ⌃⌥← / ⌃⌥→ | Espace précédent / suivant (ou glisser à deux doigts sur la barre) |
| ⌘F / ⌘G / ⇧⌘G | Rechercher dans la page / suivant / précédent |
| ⌥-clic sur un lien | Aperçu flottant (Échap ou ⌘W pour fermer, ⌘↩ pour l'ouvrir en onglet) |
| ⇧⌘A | Onglets archivés |
| ⇧⌘L | Remplir avec 1Password |
| ⌘, | Réglages (veille, archivage, bloqueur) |
| ⌥⌘I | Inspecteur web (ou clic droit > Inspecter l'élément) |
| ⌥⌘P | Image dans l'image (vidéo de la page) |
| ⌘P / ⇧⌘S | Imprimer / enregistrer la page (archive web ou PDF) |
| ⌥⌘U | Code source de la page |
| ⇧⌘R ou ⌥⌘R | Recharger sans le cache |
| ⌘D | Épingler / désépingler |
| ⌘1…⌘9 | Aller à l'onglet n |
| ⌃1…⌃5 | Changer d'espace |
| ⌃⇥ / ⌃⇧⇥ | Onglet suivant / précédent |
| ⌘[ ⌘] ⌘R | Précédent / suivant / recharger |
| ⇧⌘C | Copier l'adresse |
| ⌘+ ⌘- ⌘0 | Zoom |
| ⌘-clic | Ouvrir le lien en arrière-plan |

## Comment c'est organisé

```
Design/vela-icon.svg      icône (source vectorielle : la constellation des Voiles)
Sources/
  Assets.xcassets         icône de l'app (toutes les tailles, depuis le PNG 1024)
  VelaApp.swift            point d'entrée, fenêtre sans barre de titre
  Commands.swift          raccourcis clavier
  Model/
    BrowserTab.swift      un onglet (WKWebView + veille + délégués WebKit)
    BrowserStore.swift    espaces, onglets, historique, veille, sauvegarde
    Omnibox.swift         « adresse ou recherche ? » + suggestions Google
    Persistence.swift     session et historique en JSON (~/Library/Application Support/Vela)
    Downloads.swift       téléchargements dans ~/Téléchargements
    SidebarLayout.swift   réglages de la barre (largeur, réduite, à droite, mode compact)
    ContentBlocker.swift  bloqueur de pubs et pisteurs (WKContentRuleList)
    Extensions.swift      extensions web (WKWebExtensionController)
    ExtensionSupport.swift adaptation des extensions Chrome, identifiant Chrome, Chrome Web Store
    NativeMessaging.swift messagerie native (extension ↔ app du Mac)
    OnePassword.swift     1Password par la ligne de commande op (liste, remplissage, code 2FA)
    BrowserImport.swift   lecture d'Arc, Dia et des navigateurs Chromium (profils, favoris, onglets, historique)
    Favicons.swift        icônes des sites, lues sur la page et gardées en cache
  Views/
    BrowserView.swift     mise en page, carte de la page, page d'accueil
    Sidebar.swift         barre latérale (Essentials, espace, épinglés, onglets, pied)
    SidebarChrome.swift   poignée de redimensionnement, geste entre espaces, édition d'un espace
    CommandBar.swift      barre ⌘T
    SiteTech.swift        technologies du site (comme Wappalyzer, à la demande)
    PageActions.swift     clic droit sur la page, image dans l'image, enregistrer, imprimer, traduire, source
    PageOverlays.swift    recherche ⌘F, lien survolé, aperçu flottant, archives, bouclier
    SettingsView.swift    réglages (⌘,)
    ExtensionViews.swift  boutons des extensions et réglages Extensions
    Onboarding.swift      écran d'accueil et panneau d'import
    Components.swift      fond translucide, favicon, boutons
```

## La barre latérale (reprise de Zen Browser)

- **Mise en page de Dia** : la barre du haut (barre latérale, ← → ↻, adresse, actions) est toujours au-dessus
  de la page, à la même hauteur. La barre latérale porte les feux dans son en-tête (sans feux, pas d'en-tête : les favoris montent) ;
  en s'affichant (⌘S), elle glisse et pousse la page, sans rien faire sauter. Masquée, les feux disparaissent
  aussi et reviennent avec la barre flottante (souris au bord gauche).
- **Feux de la fenêtre** (`Sources/Views/WindowButtons.swift`) : en fenêtre, ce sont les vrais boutons de macOS
  posés dans l'en-tête de la barre latérale, à 25 pt du bord et du haut comme Dia (ils glissent avec la barre).
  Rouge : confirmation avec le nombre d'onglets par espace (« Ne plus demander »). En plein écran, comme Zen :
  ils restent à macOS, dans la bande qui descend avec la barre des menus.

- **Favoris** : grille en haut, propre à chaque espace (clic droit sur un onglet > Ajouter aux Essentials).
- **Épinglés** : propres à chaque espace ; clic sur le nom de l'espace pour les replier.
- **Effacer** : sous les épinglés, ferme tous les onglets non épinglés de l'espace.
- **Largeur** : tire le bord de la barre (169 à 500 px), double-clic pour revenir à 230 px.
  Tirée tout à gauche, elle passe en mode compact.
- **Pied** : téléchargements (en bas à gauche), espaces, et « + » pour un nouvel onglet ou un nouvel espace.
- Clic droit sur le pied : barre étendue, mode compact, barre à droite.

## Repris d'Arc et Zen

- **Aperçu flottant** (Peek d'Arc, Glance de Zen) : ⌥-clic sur un lien, ou clic droit > « Ouvrir dans un aperçu ».
  La page s'ouvre dans une carte par-dessus ; « Ouvrir dans un onglet » la garde sans la recharger.
- **Archives** (Arc) : les onglets fermés, et ceux non épinglés pas ouverts depuis 24 h, vont dans les archives
  (⇧⌘A, ou menu « … » de l'espace). Ils apparaissent aussi dans ⌘T. Délai réglable (⌘,), ou jamais.
- **Session séparée par espace** (profils d'Arc) : menu « … » de l'espace > Session séparée (activée d'office
  pour les nouveaux espaces). Cookies, connexions et historique propres à l'espace, pour avoir par exemple
  deux comptes Google. Une icône 👤 à côté du nom le signale. Chaque espace a sa propre grille de favoris, dans sa session.
- **Extensions** (Réglages ⌘, > Extensions) : extensions Chrome reprises d'Arc, Dia ou Chrome en un clic,
  Chrome Web Store (lien), dossier/.zip/.crx, ou extension Safari d'une app (Bitwarden…).
  Vela adapte les extensions Chrome à WebKit et relie la messagerie native comme Chrome :
  **1Password** parle à son app. Dans 1Password : Réglages > Navigateur > Ajouter un navigateur > Vela.
- **Écran d'accueil** au premier lancement (comme Arc et Dia) : présentation, import, réglages rapides,
  navigateur par défaut. Fichier > Écran d'accueil… pour le revoir.
- **Import** (accueil, ou Fichier > Importer depuis un navigateur…) : Arc (espaces, favoris, épinglés, onglets),
  Dia (profils, épinglés, onglets, archives ; sa grille d'icônes est chiffrée), Chrome, Edge, Brave, Vivaldi.
  Un espace par profil avec sa propre session ; plusieurs navigateurs cochés sont fusionnés par nom d'espace.
  Historique compris ; pas les connexions ni les mots de passe.
- **Contrôles du site** (bouton à droite de l'adresse, comme Arc) : partager, capture de la zone visible,
  **capture de la page entière** (PNG dans Téléchargements, copiée), copier le lien, extensions,
  bloqueur et zoom pour ce site, inspecteur, effacer le cache ou les cookies du site.
- **Technologies du site** (contrôles du site) : frameworks, CMS, serveur, hébergeur, statistiques… comme
  Wappalyzer, mais lancé seulement quand on clique : une centaine de signatures, rien en arrière-plan.
- **Captures** : ⇧⌘1 zone visible, ⇧⌘2 page entière (PNG dans Téléchargements, copiée).
- **Clic droit sur la page** (comme Dia et Chrome) : précédent, suivant, recharger, enregistrer sous, imprimer,
  partager, copier l'adresse, traduire (Google Traduction), image dans l'image, captures, technologies du site, entrées des extensions
  (1Password…), code source, inspecter. Sur une vidéo : « Image dans l'image ».
- **Image dans l'image** (comme Arc) : en quittant un onglet qui joue une vidéo, elle continue dans une petite
  fenêtre, et revient dans sa page au retour (Réglages > Onglets pour le couper). WebKit la désactive d'office
  dans les apps : Vela la réactive.
- **Adresse du lien survolé** en bas de la page, **⌘F**, et `window.prompt()` pris en charge.

## La batterie

- **Bloqueur de pubs et de pisteurs** intégré à WebKit (liste de Peter Lowe, environ 3 500 domaines, mise à jour
  chaque semaine). Le bouclier de la barre d'adresse l'autorise sur un site qui fonctionne mal.
- La session n'est réécrite sur le disque que si elle a changé ; l'historique (plusieurs Mo) n'est même réencodé que s'il a changé.

- Au lancement, seul l'onglet affiché charge sa page.
- Un onglet non regardé depuis 10 minutes est mis en veille : WebKit arrête son processus.
  Son titre devient gris ; au clic, la page revient avec son historique ← → (gardé aussi entre deux lancements).
  Un onglet qui joue une vidéo ou de la musique, ou qui utilise la caméra ou le micro, n'est pas mis en veille.
- Le délai se règle dans les Réglages (⌘,).

## À savoir

- **1Password** — Suggestions dans les champs : une carte apparaît sous un champ identifiant ou mot de passe.
  Sinon bouton clé de la barre d'adresse ou **⇧⌘L**, par la ligne de commande officielle `op`
  (`brew install 1password-cli`, puis 1Password > Réglages > Développeur > « Intégrer à la CLI 1Password »).
  L'extension de navigateur 1Password exige un navigateur signé « Developer ID » (compte développeur payant).
- Vela se présente comme le Safari installé (version lue dans Safari.app) : sinon Google refuse la connexion (« navigateur pas sécurisé »).
- Pour en faire ton navigateur par défaut : Réglages Système > Bureau et Dock > Navigateur web par défaut.

## Idées pour la suite

- Glisser-déposer pour réordonner les onglets
- Aperçu de l'onglet au survol (comme Zen)
- Mode « une seule barre » : l'adresse dans la barre latérale
- Écran partagé (deux pages côte à côte)
- « Little Arc » : une petite fenêtre pour les liens ouverts depuis d'autres apps
- Interroger ton LLM local depuis la barre de commande
