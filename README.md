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

Pour l'installer dans Applications (ferme Vela, la remplace et la relance) :

```bash
scripts/install.sh
```

Le script signe avec le certificat « Developer ID Application » s'il est dans le trousseau (compte développeur
payant : Xcode > Réglages > Comptes > Gérer les certificats > + > Developer ID Application), sinon avec
« Apple Development ». 1Password n'accepte de relier son extension qu'à un navigateur signé Developer ID.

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
| ⌘F / ⌘G / ⇧⌘G | Rechercher dans la page (« 3 sur 12 ») / suivant / précédent |
| ⌘J | Assistant IA (panneau à droite) |
| ⌘C ⌘C | Sur un texte sélectionné : Reformuler directement |
| ⌘N / ⇧⌘N | Nouvelle fenêtre / nouvelle fenêtre privée |
| ⌃⇧= | Nouvel écran partagé |
| ⌥-clic sur un lien | Aperçu flottant (Échap ou ⌘W pour fermer, ⌘↩ pour l'ouvrir en onglet) |
| ⌘Y | Historique (par jour, avec recherche) |
| ⇧⌘A | Onglets archivés |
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
    BrowserStore.swift    état du navigateur (propriétés), veille, sauvegarde ; le reste en extensions :
    BrowserStore+Tabs.swift       onglets, épingles, favoris, glisser-déposer
    BrowserStore+Spaces.swift     espaces et sessions séparées
    BrowserStore+Split.swift      écran partagé (et dépôt d'un onglet sur la page)
    BrowserStore+Peek.swift       aperçu flottant, aperçu au survol
    BrowserStore+History.swift    archives et historique
    BrowserStore+Page.swift       contrôles du site, ⌘F
    BrowserStore+CommandBar.swift barre ⌘T
    BrowserStore+Import.swift     import depuis un autre navigateur
    Assistant.swift       assistant IA (⌘J) : conversation, fournisseurs, surlignage
    AssistantProviders.swift  Apple Intelligence, Ollama (installation), cloud (trousseau)
    AssistantHistory.swift / AssistantUsage.swift  historique et usage, gardés sur le Mac
    SelectionActions.swift / LinkPreview.swift / WebSearch.swift  sélection, survol des liens, recherche web
    PageAgentPlan.swift / PageAgent.swift  agir sur la page (plan, exécution dans WebKit, tableaux en CSV)
    Omnibox.swift         « adresse ou recherche ? » + suggestions Google
    Persistence.swift     session et historique en JSON (~/Library/Application Support/Vela)
    Downloads.swift       téléchargements dans ~/Téléchargements
    SidebarLayout.swift   réglages de la barre (largeur, réduite, à droite, mode compact)
    ContentBlocker.swift  bloqueur de pubs et pisteurs (WKContentRuleList)
    Extensions.swift      extensions web (WKWebExtensionController)
    ExtensionSupport.swift adaptation des extensions Chrome, identifiant Chrome, Chrome Web Store
    NativeMessaging.swift messagerie native (extension ↔ app du Mac)
    BrowserImport.swift   lecture d'Arc, Dia et des navigateurs Chromium (profils, favoris, onglets, historique)
    Favicons.swift        icônes des sites, lues sur la page et gardées en cache
  Views/
    BrowserView.swift     mise en page, carte de la page, page d'accueil
    Sidebar.swift         barre latérale (en-tête, favoris, espace, épinglés)
    SidebarRows.swift     lignes d'onglets, adresse, ← → ↻
    SidebarFooter.swift   pied (téléchargements, espaces, « + »)
    SidebarCollapsed.swift barre réduite aux icônes
    SidebarDragDrop.swift glisser-déposer et aperçu au survol des onglets
    AssistantPanel.swift / AssistantSetup.swift / AssistantUsageView.swift  panneau de l'assistant
    SelectionPopup.swift / LinkPreviewCard.swift / LittleVela.swift / WindowButtons.swift
    SidebarChrome.swift   poignée de redimensionnement, geste entre espaces, édition d'un espace
    CommandBar.swift      barre ⌘T
    SiteTech.swift        technologies du site (comme Wappalyzer, à la demande)
    PageActions.swift     clic droit sur la page, image dans l'image, enregistrer, imprimer, traduire, source
    PageOverlays.swift    recherche ⌘F, lien survolé, aperçu flottant, archives, bouclier
    SettingsView.swift    réglages (⌘,)
    ExtensionViews.swift  boutons des extensions et réglages Extensions
    Onboarding.swift      écran d'accueil et panneau d'import
    Components.swift      fond translucide, favicon, boutons
Tests/                    Swift Testing (⌘U) : Omnibox, Persistence, Migration, BrowserImport, PageAgent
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

- **Une seule barre** (Arc) : boutons de la fenêtre, ← → ↻ et adresse dans la barre latérale ; la page monte
  jusqu'en haut. Barre masquée (⌘S) : elle flotte au survol du bord, avec les boutons de la fenêtre.
- **Glisser-déposer** des onglets : réordonner, épingler, mettre en favori, changer d'espace, ou les déposer
  sur la page pour un écran partagé.
- **Aperçu de l'onglet au survol** (Zen) : miniature, titre et adresse dans une carte à côté de la barre.
- **Écran partagé** (Arc) : ⌃⇧=, clic droit sur un onglet, 3e bouton de l'aperçu, ou glisser un onglet sur une
  moitié de la page. Poignée pour les largeurs (double-clic : moitié-moitié), clic pour choisir la page active.
- **Little Vela** (Little Arc) : un lien ouvert depuis une autre app arrive dans une petite fenêtre ;
  « Ouvrir dans Vela » l'envoie dans la fenêtre principale sans la recharger (Réglages > Général).

- **Aperçu flottant** (Peek d'Arc, Glance de Zen) : ⌥-clic sur un lien, clic droit > « Ouvrir dans un aperçu »,
  ou un lien qui ouvre une nouvelle fenêtre depuis un favori ou un onglet épinglé. La carte surgit du point de
  clic ; « Ouvrir dans un onglet » la garde sans la recharger, ou « écran partagé ».
- **Archives** (Arc) : les onglets fermés, et ceux non épinglés pas ouverts depuis 24 h, vont dans les archives
  (⇧⌘A, ou menu « … » de l'espace). Ils apparaissent aussi dans ⌘T. Délai réglable (⌘,), ou jamais.
- **Historique** (⌘Y) : pages visitées groupées par jour, recherche, effacer la dernière heure / aujourd'hui / tout.
- **Onglets en double** : ouvrir une page déjà ouverte affiche son onglet ; menu de l'espace > « Fermer les
  onglets en double ».
- **Notifications des sites** (Gmail, Google Chat…) : dans le centre de notifications de macOS, autorisation par
  site (Réglages > Général). Le site doit rester ouvert dans un onglet (il n'est alors pas mis en veille).
- **Règles de liens** (Air Traffic Control d'Arc) : clic droit sur un onglet > « Toujours ouvrir github.com dans »,
  ou Réglages > Onglets. Les liens de ce site venus d'autres apps s'ouvrent dans l'espace choisi.
- **Session séparée par espace** (profils d'Arc) : menu « … » de l'espace > Session séparée (activée d'office
  pour les nouveaux espaces). Cookies, connexions et historique propres à l'espace, pour avoir par exemple
  deux comptes Google. Une icône 👤 à côté du nom le signale. Chaque espace a sa propre grille de favoris, dans sa session.
- **Chrome Web Store** : sur la page d'une extension, bandeau « Ajouter à Vela » (le bouton du site est grisé hors de Chrome).
- **Localisation des sites** : demandée la première fois, réponse retenue par site (Réglages > Général pour l'oublier).
- **Navigation privée verrouillée par Touch ID** (Réglages > Général, désactivé d'office) : quand le Mac se verrouille,
  se met en veille, ou après 5 minutes dans une autre app.
- **Précédent / suivant en fondu** (geste à deux doigts ou boutons), au lieu du glissement de page.
- **Mises à jour** (Réglages > Général, ou menu Vela > Rechercher les mises à jour…) : recherche automatique
  une fois par jour (dernière Release GitHub avec un .dmg), installation automatique en option. La nouvelle version
  doit être signée par le même certificat Developer ID ; Vela la remplace et se relance.
- **Extensions** (Réglages ⌘, > Extensions, présenté comme dans Safari) : extensions Chrome reprises d'Arc, Dia ou Chrome en un clic,
  Chrome Web Store (lien), dossier/.zip/.crx, ou extension Safari d'une app (Bitwarden…).
  Vela adapte les extensions Chrome à WebKit et relie la messagerie native comme Chrome :
  Une extension qui parle à une app du Mac (messagerie native) est reliée à cette app.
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
  , code source, inspecter. Sur une vidéo : « Image dans l'image ».
- **Image dans l'image** (comme Arc) : en quittant un onglet qui joue une vidéo, elle continue dans une petite
  fenêtre, et revient dans sa page au retour (Réglages > Onglets pour le couper). WebKit la désactive d'office
  dans les apps : Vela la réactive.
- **Adresse du lien survolé** en bas de la page, **⌘F**, et `window.prompt()` pris en charge.

## L'assistant IA (⌘J)

- **Où il tourne** (Réglages > Assistant, ou au premier ⌘J) : Apple Intelligence (sur le Mac, rien à installer),
  Ollama (installé en un clic, modèle choisi selon la mémoire du Mac), un serveur à toi (vLLM, LM Studio…), ou
  un service cloud avec ta clé d'API rangée dans le trousseau : Claude, ChatGPT, Gemini, Mistral, OpenRouter.
- **Panneau à droite** : il lit la page ouverte (« Cet onglet ») et d'autres onglets cités avec @ ; raccourcis
  Résumer, Traduire, Extraire un tableau ; **surligner dans la page** les éléments de sa réponse.
- **Recherche web** (pastille 🌐, ou « cherche… » dans la question) : DuckDuckGo, lecture des 3 premières pages,
  sources citées [1], [2] et cliquables.
- **Texte sélectionné** : barre Expliquer · Résumer · Traduire · Reformuler · Demander, réponse dans une bulle,
  « Continuer dans le chat ». **Mes actions** (Réglages > Assistant) : tes propres boutons, nom + consigne.
- **Point sur l'espace** (/espace, « résume mes onglets ») : les 12 onglets les plus récents lus ensemble ; un
  onglet en veille est lu en version publique.
- **Résumé des liens au survol** : la souris reste sur un lien, une carte résume la page visée (sans tes cookies ;
  désactivé d'office avec un assistant cloud).
- **Agir sur la page** (« remplis… », « saisis… », « clique… », « coche… », ou /remplir) : l'assistant remplit,
  choisit, coche et clique tout de suite ; seuls les clics qui engagent (envoyer, payer, supprimer) attendent ton
  accord. Les champs mot de passe et carte bancaire ne sont jamais lus ni remplis.
- **Commandes « / »** : /remplir, /chercher, /resumer, /espace, /traduire, /tableau, /page (sinon l'intention est devinée).
- **Tableaux → CSV** : les tableaux de la page, copiés ou enregistrés en CSV (exact, sans passer par le modèle).
- **Historique** des conversations et **usage** (tokens, contexte, coût estimé pour Claude), gardés sur le Mac.

## La batterie

- **Bloqueur de pubs et de pisteurs** intégré à WebKit (liste de Peter Lowe, environ 3 500 domaines, mise à jour
  chaque semaine). Le bouclier de la barre d'adresse l'autorise sur un site qui fonctionne mal.
- La session n'est réécrite sur le disque que si elle a changé ; l'historique (plusieurs Mo) n'est même réencodé que s'il a changé.

- Au lancement, seul l'onglet affiché charge sa page.
- Un onglet non regardé depuis 10 minutes est mis en veille : WebKit arrête son processus.
  Son titre devient gris ; au clic, la page revient avec son historique ← → (gardé aussi entre deux lancements).
  Un onglet qui joue une vidéo ou de la musique, ou qui utilise la caméra ou le micro, n'est pas mis en veille.
- Le délai se règle dans les Réglages (⌘,).
- Comme Safari : quand macOS manque de mémoire, tous les onglets cachés passent en veille sans attendre.
- Les onglets cachés ne sont plus dessinés (WebKit suspend leur rendu et ralentit leurs minuteurs).
- Réglages > Apparence > « Effets de transparence » : fonds unis au lieu des flous, moins de travail pour le GPU.

## À savoir

- Vela se présente comme le Safari installé (version lue dans Safari.app) : sinon Google refuse la connexion (« navigateur pas sécurisé »).
- Pour en faire ton navigateur par défaut : Réglages Système > Bureau et Dock > Navigateur web par défaut.

## Idées pour la suite

- Écran de consommation : mémoire et CPU par onglet

## Pour tester

Sur le Bureau : **Réinitialiser Vela.command** remet Vela à zéro (tout est mis de côté dans
~/Library/Application Support/Vela-sauvegardes/), **Restaurer Vela.command** remet une sauvegarde en place.
