# AlphaNote - Guide Utilisateur Complet

Version du guide : 23 octobre 2026  
Plateforme : macOS 14+

## 1. Vue d'ensemble

AlphaNote est un bloc-notes de capture immédiate, inspiré d'Antinote : une fenêtre
flottante, un raccourci global, et des mots en première ligne qui changent le
comportement de la note (`math`, `list`, `code`, `timer`).

Principes :
- **Éphémère** : écrire et jeter doivent coûter le même effort. Les notes vides
  disparaissent seules ; on épingle ce qui doit rester.
- **Zéro friction** : un raccourci pour ouvrir, Échap pour cacher. La fenêtre
  mémorise sa place et suit l'espace actif.
- **Les mots sont des commandes** : la première ligne pilote le mode.
- **Local-first** : base SQLite locale ; Nextcloud en option.

## 2. Première utilisation

1. Lancez AlphaNote.
2. Appuyez sur le raccourci global (⌥A par défaut, réglable dans Réglages › Général).
3. Écrivez. Tapez `math`, `list`, `code` ou `timer` en première ligne, ou choisissez
   le mode dans la pastille en haut à droite.
4. Échap cache la fenêtre.

## 3. Interface principale

La fenêtre ne contient que :
- Une barre fine : bouton du volet des notes, titre de la note, pastille de mode
  (menu), menu d'actions (épingler, renommer, dupliquer, copier, archiver,
  supprimer), bouton nouvelle note.
- L'éditeur, qui occupe tout le reste.

Volet des notes (`⌥⌘L`) : colonne de gauche qui **pousse** l'éditeur (il ne le
recouvre pas) et reste ouverte d'une session à l'autre. Recherche (texte +
sémantique locale), notes épinglées, notes, archives ; chaque ligne montre le
titre, la date et un aperçu. ↑ / ↓ dans la recherche changent de note, Entrée
ouvre le premier résultat, Échap referme le volet. Clic droit pour les actions.

Volets éphémères :
- **Demande en langage naturel** (`⌘K`) : une phrase, un mode choisi, une action
  locale (voir §5.6). Dictée possible via le micro.
- **Toast** en bas : retour des actions (archivée, copiée, mode appliqué…).

### 3.1 Création et suppression

- `⌥⌘N`, le bouton en haut à droite, ou swiper au-delà de la dernière note.
- Swiper depuis une note vide la supprime. Les notes vides sont supprimées quand la
  fenêtre se cache (réglable).
- Supprimer une note non vide demande confirmation ; la suppression est logique
  (`soft delete`) pour la synchronisation.

## 4. Navigation et raccourcis

- Raccourci global (défaut `⌥A`) : afficher / masquer.
- `Échap` : fermer la demande ⌘K, sinon cacher la fenêtre.
- `⌥⌘N` : nouvelle note · `⌥⌘←` / `⌥⌘→` : note précédente / suivante.
- `⌥⌘L` : afficher / masquer le volet des notes · `⇧⌘F` : rechercher dans les notes.
- `⌘K` : demande en langage naturel.
- `⌥⌘R` : note vocale (enregistrer, puis terminer).
- `⌥⌘1` … `⌥⌘5` : mode Texte, Math, Liste, Code, Minuteur.
- `⇧⌘L` (réglable) : convertir la note en liste.
- `⌥⌘P` : épingler · `⌥⌘E` : archiver · `⌥⌘⌫` : supprimer.
- `⌘F` : rechercher dans la note · `⌘,` : réglages · `⇧⌘H` : aide.
- Swipe horizontal (trackpad) dans l'éditeur.

## 5. Modes de note

Un seul éditeur sert à tous les modes texte : changer de mode ne détruit jamais
l'éditeur, le focus ni le curseur. Le mode ne fait que décorer le texte.

### 5.1 Texte (par défaut)

Aucun mot-clé. Les adresses web sont cliquables.

### 5.2 `math`

Activez avec `math` ou `math: Mon titre`.

- Variables : `loyer: 900`. `nom: expr =` affiche aussi le résultat.
- Résultat inline sur toute ligne terminée par `=`.
- Opérateurs `+ - * / ^`, parenthèses, `x` ou `×` pour multiplier, virgule décimale.
- Fonctions : `sqrt`, `abs`, `round`, `floor`, `ceil`, `ln`, `log`, `log2`, `exp`,
  `sin`, `cos`, `tan`, `min`, `max` ; factorielle `5!` ; constante `pi`.
- Pourcentages : `50% of 200 =`, `prix - 15% =`, variables en pourcentage
  (`tva: 21%` puis `total + tva =` ajoute 21 % de `total`).
- Unités : `10 kg + 500 g =` (résultat dans la première unité), `12 km to mi =`,
  `72°F to °C =`. Unités incompatibles : `⚠︎ unités incompatibles`.
- Devises : `100 USD to EUR =`. Taux BCE (Frankfurter) avec repli, mis en cache
  une heure. Pendant le chargement, la ligne affiche `…`.
- `//` commence un commentaire. Les mots inconnus sont ignorés (`5 pommes + 3 =`).
- Si une ligne avec `=` ne peut plus être évaluée, la partie droite est vidée.

### 5.3 `list`

Activez avec `list` ou `list: Courses`.

- Chaque ligne non vide est un élément ; cliquez la case en marge pour cocher.
- Une ligne cochée se termine par le déclencheur (défaut `/x`, réglable).
- `# Titre`, `## Sous-titre` pour les sections ; `// texte` pour un commentaire.
- Entrée après une ligne commençant par `- ` continue la puce ; Entrée sur une puce
  vide la retire.
- `⇧⌘L` convertit n'importe quelle note (les virgules deviennent des lignes).

### 5.4 `code`

Activez avec `code` ou `code: swift`. Police monospace, interligne serré.

### 5.5 `timer`

Activez avec `timer` ou `timer: focus`, ou via `⌘K` (« minuteur 25 min »).

- Minuteur, Chrono, Alarme ; préréglages 5 min à 1 h, réglage fin en minutes
  et en secondes (pas de 5 s).
- Alarme : sonne à une heure donnée (ligne `alarm 07:30`), demain si l'heure
  est passée. « réveille-moi à 7h30 » ou « alarme à 14h » la crée déjà armée.
- Le minuteur continue si vous changez de note ou cachez la fenêtre, et est
  restauré au redémarrage.
- Sonnerie au choix dans Réglages › Général › Minuteur : dix sonneries
  (Minuterie, Cloche, Téléphone, Réveil, Alerte, Montre, Sonar, Cristal, Bois,
  Pulsation) ou Verre (macOS) ; ▶︎ pour écouter.
- À la fin : sonnerie en boucle jusqu'à « Arrêter la sonnerie », icône du Dock
  qui rebondit.
- Espace démarre / met en pause.
- « minuteur 25 min » depuis une note vide la transforme en minuteur ; depuis
  une note qui a du texte, un nouveau minuteur est créé et ouvert.

### 5.6 `vault` — notes sécurisées

Pour les jetons, mots de passe et autres secrets. Activez avec `vault` ou
`vault: Banque`, ou le mode « Coffre » (⌘⌥6).

- Le corps de la note est chiffré sur l'appareil (AES-256-GCM, clé dérivée du
  mot de passe maître) avant d'être enregistré ou synchronisé : Nextcloud et la
  synchro Wi-Fi ne voient que des données illisibles. Seul le titre (la
  première ligne) reste lisible, dans la liste et la recherche.
- Mot de passe maître : choisi une fois, le même sur le Mac, l'iPhone et
  Android. Il n'est envoyé nulle part et ne peut pas être récupéré.
- Ouverture par Touch ID / Face ID / empreinte, ou le mot de passe maître. Le
  coffre se referme après 5 minutes sans usage (réglable), quand l'app passe en
  arrière-plan sur téléphone, ou avec « Verrouiller le coffre ».
- L'IA et la barre de commande n'ont jamais accès à une note sécurisée ; elle
  n'entre pas dans la recherche sémantique. Pas d'images dans le coffre.
- Une note qui avait déjà du texte avant de passer au coffre a pu être
  synchronisée en clair auparavant : pour un vrai secret, créez la note en
  mode coffre d'abord.

### 5.7 Notes vocales

Le bouton micro de la barre du haut (`⌥⌘R`) enregistre ta voix **et** la
transcrit en même temps.

- Pendant l'enregistrement, un bandeau montre la durée et le texte reconnu.
  « Terminer » ajoute la note vocale à la note, « Annuler » jette tout.
- La transcription devient du texte ordinaire de la note (modifiable,
  cherchable, synchronisé). L'enregistrement s'écoute dans la barre sous
  l'éditeur ; le supprimer laisse le texte.
- La transcription utilise la reconnaissance vocale du système, sur l'appareil
  quand la langue le permet, sinon par les serveurs d'Apple (ou de Google sur
  Android). Si elle est refusée ou indisponible, l'audio est gardé quand même
  et le bandeau dit pourquoi le texte manque.
- Avec la synchronisation Nextcloud, le fichier audio suit la note (comme les
  images) : il s'écoute sur tes autres appareils après leur synchro. Tant qu'il
  n'est pas arrivé, la barre indique « Enregistrée sur un autre appareil ».
  Sans Nextcloud, le fichier reste sur l'appareil qui l'a enregistré ; la
  synchro Wi-Fi directe ne transporte que le texte.
- Pas de note vocale dans une note sécurisée (l'audio ne serait pas chiffré).

### 5.8 Ranger la liste : rayons, forme, mois, tri

Le bouton de rangement du volet des notes (à droite de la recherche) choisit
comment la liste est découpée. Les sections se replient.

- **Par date** : l'ordre habituel.
- **Par rayon** : le thème de chaque note. Écris `thème : Cuisine` sur une
  ligne (ou menu de la note › « Thème… ») : c'est du texte, il se synchronise.
  Une note sans cette ligne reçoit un rayon **proposé**, calculé sur l'appareil
  (aucune IA, aucun réseau) : par ressemblance avec les notes déjà rangées,
  puis d'après le vocabulaire de cinq rayons (Informatique, Image & son,
  Argent & papiers, Vie perso, Cuisine), puis d'après sa forme (lignes de
  terminal ou de code → Informatique). Le reste va dans « Sans thème ».
- **Par forme** : ce qu'est la note, pas son sujet — commandes et code,
  listes, liens, une seule ligne, textes longs, textes courts, calculs,
  minuteurs. Calcul local.
- **Par mois de création**.
- **Tri à faire** : ce qui est probablement à archiver ou à supprimer —
  doublons probables (même début ; la plus ancienne est gardée), minuteurs,
  liens seuls, notes d'une seule ligne. Le menu « … » d'une section archive
  ou supprime (après confirmation) toute la section. Une note épinglée,
  sécurisée ou portant une pièce jointe n'y figure jamais.

**Ranger avec JEV** (même menu) : à ta demande seulement, le titre et le début
de chaque note sans thème sont envoyés à ton serveur JEV, qui choisit un rayon
parmi les cinq ; le rayon est écrit dans la note (`thème : …`). Une fenêtre
dit combien de notes partent et vers quel serveur avant tout envoi. Les notes
sécurisées et celles qui ont déjà un thème ne partent jamais ; une note trop
vague reste sans thème. C'est le seul cas où du contenu de notes quitte
l'appareil pour l'IA.

Import Apple Notes (Réglages › Synchronisation) : le dossier d'origine devient
le thème, les dates d'origine sont gardées, les « Suppressions récentes » sont
ignorées. Relancer l'import complète les notes déjà importées, sans doublon.

### 5.9 Demande en langage naturel (⌘K)

Une phrase est **classée** dans un mode, puis une action locale est appliquée.
L'IA ne rédige qu'une chose : une formule, en mode math.

- `math` : l'expression est notée dans la note, calculée par la note. Une
  demande en mots (« aire d'un cercle de rayon 3 », « mensualité d'un prêt de
  200 000 € à 3 % sur 20 ans ») devient une formule rédigée par l'IA (une
  dizaine de secondes), marquée « formule proposée par l'IA, à vérifier ».
  Désactivable dans Réglages › IA.
- `list` : les éléments (virgules) deviennent une liste cochable. Un lien de
  recette devient la liste de ses ingrédients (lue dans la page, sans IA).
- `timer` : crée une note minuteur / chrono / alarme (« sonne à 18h15 »).
- `code` : passe la note en mode code.
- `plain` : rien n'est appliqué.

Pendant la saisie, une pastille `MODE ?` montre la prévision par mots-clés. Après
envoi, le toast indique `Mode X via JEV` ou `via mots-clés`, et la raison si le
serveur JEV n'a pas répondu.

La recherche du volet des notes combine filtre texte et similarité sémantique
locale (embeddings hash-64, aucun réseau).

## 6. Réglages

### 6.1 Général

- Raccourci global : activé, combinaison (cliquez le champ puis appuyez).
  Le raccourci est physique : l'étiquette suit la disposition du clavier.
- Toujours au premier plan.
- Afficher dans le Dock / dans la barre des menus (l'un des deux reste actif).
- Supprimer les notes vides à la fermeture.

### 6.2 Apparence

- Thème : Système / Clair / Sombre (appliqué à toutes les fenêtres).
- Couleurs : six thèmes coordonnés (Encre & or par défaut, Corail, Sauge, Lavande, Framboise, Bleu nuit). Chacun change l'accent (contours, cases, curseur) et la teinte des fonds, de jour comme de nuit. L'icône du Dock prend la couleur du thème pendant que l'app tourne ; celle du Finder reste corail. Sur Android, l'icône de lancement suit aussi.
- Taille du texte : 10 à 24.
- Déclencheur « coché » ; raccourci « Convertir en liste ».

### 6.3 Synchronisation

- Nextcloud : activation, serveur, utilisateur, mot de passe d'application,
  intervalle, test, sync manuelle.
- Imports : Nextcloud Notes (dossier .md/.txt) et Apple Notes.

### 6.4 IA

- Sans serveur, un petit modèle embarqué classe la demande sur l'appareil
  (toast « via modèle local ») ; les mots-clés ne servent plus qu'en dernier
  recours.
- Activation du routage de mode par serveur JEV (désactivé par défaut,
  facultatif).
- Rédaction de formules : Apple Intelligence sur l'appareil quand il est
  disponible (Mac M1 ou plus récent, iPhone 15 Pro ou plus récent), sinon le
  serveur JEV s'il est configuré.
- URL du serveur, délai, test.
- Jeton d'accès (ID et secret) : pour un serveur publié derrière Cloudflare Access
  (ex. `https://jev.cobaltfilms.be`), joignable sans VPN. Le secret reste dans le
  trousseau. Vide pour un serveur du réseau local ou de Tailscale.
- Transparence : le schéma exact envoyé est affiché (un champ `mode`, enum).
- Sans serveur, AlphaNote reste sur les mots-clés et l'écran le dit.

### 6.5 Mises à jour

- Appcast (par défaut `appcast.json` du dépôt GitHub d'AlphaNote), vérifié au
  lancement et à la demande.
- Installation : seulement depuis les versions publiées sur
  `github.com/cobaltfilms/AlphaNote`, et seulement si l'app téléchargée est
  signée Developer ID par Cobalt Films (même équipe et même identifiant que
  l'app installée), notarisée par Apple, et plus récente que la version
  installée. Sinon rien n'est installé.
- Un build local signé ad hoc ne peut pas vérifier de signature : il ouvre la
  page de la version dans le navigateur, et l'installation se fait à la main.
  Les versions jusqu'à la 0.6.2 n'avaient pas cette vérification : elles
  installaient la mise à jour sans contrôler sa signature.

### 6.6 Avancé

- Dossier de la base : affichage, déplacement (copie + relance), Finder.
- Export JSON (toutes les notes actives) et Markdown (un fichier par note).

## 7. Synchronisation Nextcloud

### 7.1 Pré-requis

- URL Nextcloud (HTTPS recommandé), identifiant, mot de passe d'application.

### 7.2 Détails techniques

- Dossier distant `AlphaNote/notes/` + `manifest.json` ; un JSON par UUID.
- Sync toutes les N minutes, 30 s après une modification locale, et au lancement.
- Les notes distantes dont l'ETag n'a pas changé ne sont pas re-téléchargées.
- Conflit : `updatedAt` le plus récent gagne, puis `lastModifiedByDeviceId`.
- Suppressions propagées ; tombstones purgés après 30 jours.

## 8. Données, stockage, sécurité

- Base SQLite (GRDB) `alphanote.sqlite` dans le dossier configuré (par défaut
  `~/Library/Application Support/AlphaNote`).
- Écritures groupées : une sauvegarde au plus toutes les 400 ms par note, et
  immédiate quand on change de note ou cache la fenêtre.
- Mot de passe Nextcloud dans le trousseau macOS.
- Signature : les versions publiées après la 0.6.2 sont signées Developer ID
  (Cobalt Films), en runtime renforcé, et notarisées par Apple ; les versions
  jusqu'à la 0.6.2 étaient signées ad hoc. Un build local
  (`scripts/build-app.sh`) reste ad hoc : il change d'identité à chaque build,
  et macOS redemande l'accès au trousseau.

## 9. Dépannage

- **Raccourci muet** : vérifiez Réglages › Général ; une autre app peut l'utiliser.
- **Sync en erreur** : « Tester la connexion » ; vérifiez le WebDAV
  (`remote.php/dav/files/<utilisateur>/`).
- **Devise `…`** : taux en cours de chargement, ou pas de réseau.
- **Base introuvable** : Réglages › Avancé › Afficher dans le Finder. Si le dossier
  configuré est inaccessible, AlphaNote revient au dossier par défaut et l'indique.
- **Note disparue** : volet des notes › Archives ; notes vides supprimées à la
  fermeture (réglable).

## 10. Confidentialité

Les notes vivent dans la base locale. Voici **tout** ce qui quitte l'appareil,
et quand. Pas de statistiques d'usage, pas de rapport de plantage, pas de
publicité.

- **Synchronisation Nextcloud** (si activée) : toutes les notes (un JSON par
  note), les images et les notes vocales, vers votre serveur Nextcloud, en
  HTTPS uniquement. Les notes sécurisées n'y partent que chiffrées.
- **Synchronisation Wi-Fi directe** (si activée et appairée) : le texte des
  notes entre le Mac et le téléphone appairé, sur le réseau local seulement,
  **chiffré et authentifié** (AES-256-GCM ; la clé, créée à l'appairage, ne
  circule jamais et reste dans le trousseau du Mac et le Keystore d'Android).
  Un appareil qui se fait passer pour le Mac ne reçoit rien de lisible.
  Visible sur le Wi-Fi : qu'une synchro a lieu, entre quelles adresses, quand,
  son volume, le nom du Mac et l'identifiant (aléatoire) du téléphone. Les
  pièces jointes n'y passent pas. Les versions jusqu'à la 0.6.2 synchronisaient
  en clair : après la mise à jour, il faut appairer de nouveau.
- **Dictée** (`⌘K`, barre de commande) : le son passe par la reconnaissance
  vocale du système, qui **peut l'envoyer aux serveurs d'Apple** (Mac, iPhone)
  **ou de Google** (Android). Les **notes vocales** sont transcrites sur
  l'appareil quand la langue le permet, sinon de la même façon.
- **Serveur JEV** (si activé, votre serveur) : la phrase de chaque demande
  `⌘K` ; en mode math, la phrase d'une formule à rédiger. **Ranger avec JEV**
  (à votre demande, après une fenêtre qui dit combien de notes et vers quel
  serveur) : le titre et les 700 premiers caractères de chaque note sans
  thème. Les notes sécurisées ne partent jamais.
- **Lien de recette** (mode list) : la page est téléchargée depuis son site,
  qui voit alors votre adresse IP.
- **Taux de change** (mode math, devises) : le code de la devise, vers
  Frankfurter puis open.er-api.com en repli ; aucun contenu de note.
- **Mises à jour** : au lancement et à la demande, lecture de `appcast.json`
  sur GitHub (raw.githubusercontent.com), puis téléchargement de la version
  depuis github.com si vous l'acceptez. GitHub voit votre adresse IP.
- Restent sur l'appareil : la recherche (sémantique comprise), le classement
  des demandes par le modèle local, les rayons proposés, la rédaction de
  formules par Apple Intelligence.

## 11. Support

- Menu `Aide` › `Aide AlphaNote`, ou `⇧⌘H`.
