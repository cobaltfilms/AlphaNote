# AlphaNote - Guide Utilisateur Complet

Version du guide : 20 décembre 2026  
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
sémantique locale), rayons (§5.8), notes épinglées, notes, archives ; chaque ligne montre le
titre, la date et un aperçu. ↑ / ↓ dans la recherche changent de note, Entrée
ouvre le premier résultat, Échap referme le volet. Clic droit pour les actions.

Volets éphémères :
- **Demande en langage naturel** (`⌘K`) : une phrase ; les règles d'AlphaNote
  décident de l'action, sinon la phrase va dans la note « Boîte de réception »
  (voir §5.9). Dictée possible via le micro.
- **Toast** en bas : retour des actions (archivée, copiée, mode appliqué…). Après
  une demande ⌘K, il garde 10 s un bouton « Annuler » (et « Appliquer : … »
  quand un modèle suggère un mode).

### 3.1 Création et suppression

- `⌥⌘N`, le bouton en haut à droite, ou swiper au-delà de la dernière note.
- Swiper depuis une note vide (ni texte, ni titre, ni épingle) la supprime. Les
  notes vides sont supprimées quand la fenêtre se cache (réglable).
- Supprimer une note non vide demande confirmation ; la suppression est logique
  (`soft delete`) pour la synchronisation.

## 4. Navigation et raccourcis

- Raccourci global (défaut `⌥A`) : afficher / masquer.
- `Échap` : fermer la demande ⌘K, sinon cacher la fenêtre.
- `⌥⌘N` : nouvelle note · `⌥⌘←` / `⌥⌘→` : note précédente / suivante ·
  `⌥⌘↑` / `⌥⌘↓` : rayon précédent / suivant.
- `⌥⌘L` : afficher / masquer le volet des notes · `⇧⌘F` : rechercher dans les notes.
- `⌘K` : demande en langage naturel. Notes › « Annuler la dernière action de la
  barre » la défait (sans raccourci : `⌘Z` reste à l'éditeur).
- `⌥⌘I` : Markdown brut / interprété (note de texte ou du coffre).
- `⌥⌘R` : note vocale (enregistrer, puis terminer).
- `⌥⌘U` : réunion (enregistrer ou importer, puis terminer).
- `⌥⌘1` … `⌥⌘6` : mode Texte, Math, Liste, Code, Minuteur, Coffre.
- `⇧⌘L` (réglable) : convertir la note en liste.
- `⌥⌘P` : épingler · `⌥⌘E` : archiver · `⌥⌘⌫` : supprimer.
- `⌘F` : rechercher dans la note (`⌘G` / `⇧⌘G` : suivant / précédent, `⌥⌘F` :
  remplacer) · `⌘,` : réglages · `⇧⌘H` : aide.
- Swipe horizontal (trackpad) dans l'éditeur.

## 5. Modes de note

Un seul éditeur sert à tous les modes texte : changer de mode ne détruit jamais
l'éditeur, le focus ni le curseur. Le mode ne fait que décorer le texte.

### 5.1 Texte (par défaut)

Aucun mot-clé. Les adresses web sont cliquables.

**Markdown.** Le switch « Brut | Interprété » (barre du haut sur Mac, sous le
titre sur téléphone et tablette, ou `⌥⌘I`) montre la note mise en forme :
titres `#`, **gras** `**…**`, *italique* `*…*`, barré `~~…~~`, `code`, listes et
sous-listes, cases `- [ ]` et `- [x]`, citations `>`, blocs de code, tableaux,
traits `---` et liens `[texte](adresse)`.

- « Interprété » se lit : pour écrire, repasse en « Brut ». Seules les cases se
  cochent dans les deux ; le texte de la note change alors d'un seul caractère.
- Le choix est gardé pour chaque note, sur cet appareil. Une nouvelle note
  s'ouvre en brut.
- Les liens `http`, `https` et `mailto` s'ouvrent ; les autres restent du texte.
  Une image distante n'est jamais chargée : elle devient un lien. Le HTML reste
  du texte.
- Pour les notes de texte et celles du coffre, une fois ouvertes : les autres
  modes ont leur propre affichage. Une note qui passe au coffre garde son choix.
- Une première ligne `# Titre` donne « Titre » dans la liste des notes.

### 5.2 `math`

Activez avec `math` ou `math: Mon titre`.

- Variables : `loyer: 900`. `nom: expr =` affiche aussi le résultat ; `x = 5` définit
  aussi une variable (`x = 7` plus bas la redéfinit, le nombre tapé reste). Une variable
  garde son unité (`d: 5 km` puis `d + 300 m =`) ; au carré ou au cube, elle change
  d'unité (`d: 5 m` puis `d² =` donne `25 m²`).
- Résultat inline sur toute ligne terminée par `=`. Les résultats ont jusqu'à
  4 décimales (davantage pour un très petit nombre : `1 mg to kg = 0.000001`).
- Opérateurs `+ - * / ^`, parenthèses, `x` ou `×` pour multiplier, virgule décimale.
  Le moins porte sur la puissance (`-2^2 = -4`). Milliers `1 500` ou `1.000,50`,
  notation scientifique `1e-3`, exposants `²` et `³`.
- Fonctions : `sqrt`, `abs`, `round` (`round(2.5)` = 3, `round(-2.5)` = -3), `floor`, `ceil`, `ln`,
  `log`, `log2`, `exp`, `sin`, `cos`, `tan`, `min`, `max` (`max(3,5)` ou `max(3;5)`) ;
  factorielle `5!` ; constante `pi`.
- Pourcentages : `50% of 200 =`, `prix - 15% =`, `(10+5)% of 200 =`, variables en
  pourcentage (`tva: 21%` puis `total + tva =` ajoute 21 % de `total`).
- Unités : longueurs, surfaces (`m²`, `ha`, `acre`), volumes (`l`, `cl`, `m³`, `gal`,
  `cup` = tasse américaine, `tbsp`, `tsp`), masses (`µg` à `t`, `lb`, `oz`, `st`),
  températures (`°C`, `°F`, `K`) et durées (`s`, `min`, `h`, `j`, `semaines`) : `10 kg + 500 g =`
  (résultat dans la première unité), `12 km to mi =`, `10 in to cm =`, `72°F to °C =`.
  Produits et quotients de grandeurs différentes permis (`8 h * 25 € =`) ; sommes
  de natures différentes : `⚠︎ unités incompatibles`.
- Devises : `100 USD to EUR =`. Taux BCE (Frankfurter) complétés par open.er-api.com,
  mis en cache une heure. Pendant le chargement, la ligne affiche `…` ; une devise
  qu'aucune source ne cote affiche `⚠︎ taux indisponible`.
- Nombres belges : `1 250,50 € + 100 € =` et `1.250,50 € * 2 =` (milliers à
  l'espace ou au point, virgule décimale) se lisent toujours, quelle que soit la
  langue de l'appareil.
- **L'écriture des résultats suit la langue du système** : en français (et toute
  langue à virgule décimale), virgule et espace fine entre les milliers
  (`1 350,5€`, `148,5 Go`, `132 840 images`) ; en anglais, point décimal sans
  séparateur (`1350.5€`, `148.5 Go`, `132840 images`). Tous les résultats, anciens
  calculs, devises, unités, TVA et durées compris. Une note reçue d'un appareil
  réglé dans l'autre langue garde son écriture : un résultat qui a la même valeur
  et la même unité n'est pas réécrit (sinon les deux appareils se renverraient la
  note sans fin) ; seul un résultat faux est récrit, dans l'écriture d'ici.
- TVA : `100 HT en TTC =` donne 121, `121 TTC en HT =` 100, `TVA sur 250 =` 52,5,
  `100 € HT en TTC =` 121€ (aussi `HTVA` et `TVAC`, codes en majuscules :
  `100 eur HT en TTC =` → `121 EUR`). **Une ligne sans taux écrit se calcule à
  21 %**, sur tous les appareils ; `100 HT en TTC (6 %) =` ou `100 HT en TTC à 6 % =`
  donne le taux de la ligne. Le réglage de Réglages (§6.1) est le taux que la barre
  ⌘K écrit dans une nouvelle ligne quand il n'est pas 21 % (« 100 HT en TTC » →
  `100 HT en TTC (6 %) =`) ; le changer ne modifie pas les lignes déjà écrites.
  Calcul au cent près, arrondi au demi-cent supérieur : `19,99 HT en TTC =` →
  `24,19`, `1 250,50 € HT en TTC =` → `1 513,11€`. Des variables nommées `ht`,
  `ttc` ou `tva` ne changent pas ces phrases (`tva: 6%` puis `TVA sur 250 =` utilise
  la variable, comme `tva of 200 =`).
- Dates : `jours jusqu'au 15 mars =` (ou `15/03/2027`) compte les jours depuis
  aujourd'hui (une date sans année passée cette année est celle de l'an prochain) ;
  `dans 45 jours =`, `dans 3 semaines =`, `dans 2 mois =`, `il y a 10 jours =`
  donnent la date (`jeudi 4 février 2027`). Ces résultats changent avec le jour :
  ils sont recalculés à la prochaine modification de la note.
- Durées : `1h32m15s`, `1 h 23 min 20 s`, `1h30` ou `01:32:15` se lisent comme une
  seule durée ; `5000 s en durée =` donne `1 h 23 min 20 s` (`en min`, `en h`… pour
  une seule unité). Une durée reste en heures (`8 h 30 min * 5 =` → `42 h 30 min`)
  sauf si la ligne a des jours ou des semaines (`2 j 3 h * 2 =` → `4 j 6 h`). Une
  variable garde son écriture : `d: 1h30` puis `d * 2 =` → `3 h`. `jours`,
  `semaines` (et `j`, `sem`, `days`, `weeks`) sont des unités de durée, plus des
  mots ignorés : `3 jours + 4 jours =` → `7 j`, `3 j en h =` → `72 h`.
- Un mot de tête (`poids`, `taille`, `durée`, `temps`, `débit`) ne choisit l'unité
  du résultat que si la ligne a une taille, un débit, des images, des fps ou un
  timecode (`durée 2 To à 400 Mo/s =` → `1 h 23 min 20 s`) ; sinon c'est un mot
  ignoré (`poids 70 + 5 =` → `75`).
- Tailles et débits (image, son, stockage) : `Ko Mo Go To Po` (octets, décimaux :
  1 Go = 10⁹ octets), `KB MB GB TB` (pareil, en anglais), `Kio Mio Gio Tio` et
  `KiB MiB GiB TiB` (binaires, 1 Gio = 1024³ octets), `kb Mb Gb Tb` ou `Mbit`
  (bits : la minuscule `b` est un bit, `B` et `o` un octet), débits avec `/s` ou
  `ps` (`220 Mb/s`, `400 Mo/s`, `1 Gbps`). « à », « pour » ou « en » entre deux
  grandeurs choisit l'opération qui a un sens (avec un nombre seul d'un côté,
  `2 To à 5 =`, c'est `⚠︎ unités incompatibles` : écrivez `2 To * 5`) :
  - `combien de Go pour 90 min à 220 Mb/s =` → `148.5 Go` (débit × durée) ;
  - `2 To à 400 Mo/s =` → `1 h 23 min 20 s` (taille ÷ débit) ;
  - `148,5 Go en 90 min en Mb/s =` → `220 Mb/s` (taille ÷ durée) ;
  - `1 Go en Mo =`, `100 Mb/s en Mo/s =`, `10 Go + 500 Mo =` ; `en GB`, `en Gio`…
    pour choisir l'unité du résultat, sinon la plus grande qui donne au moins 1.
- Images et fps : `1h32m15s en images à 24 fps =` → `132840 images` ;
  `132840 images à 24 fps =` → `1 h 32 min 15 s` (`en timecode` → `01:32:15:00`).
- Timecode **non-drop** `HH:MM:SS:FF`, toujours avec ses fps (`à 25 fps` ou `@ 25 fps`) :
  `01:00:00:00 à 25 fps =` → `90000 images` ; `01:00:00:00 + 00:00:10:12 à 25 fps =`
  → `01:00:10:12` ; `01:10:00:00 - 01:00:00:00 à 25 fps =` → `00:10:00:00` ;
  `durée entre 01:00:00:00 et 01:10:00:00 à 25 fps =` → `10 min` ; on peut ajouter
  des images (`+ 250 images`) ou des secondes. Fps acceptés : 23,976, 24, 25, 29,97,
  30, 48, 50, 59,94 et 60. **23,976, 29,97 et 59,94 se comptent comme 24, 30 et 60
  images par seconde** (le compte d'images du timecode non-drop ; la durée réelle
  est 0,1 % plus longue), partout, aussi pour `en images à 23.976 fps`. Le
  **drop-frame** (`01:00:00;00`) n'est pas pris en charge : la ligne le dit. Un
  timecode faux (`00:00:00:25 à 25 fps`, minutes ou secondes ≥ 60) affiche
  `⚠︎ timecode invalide` ; un débit nul, `⚠︎ débit nul`.
- `//` commence un commentaire. Les mots inconnus sont ignorés (`5 pommes + 3 =`).
  Une conversion sans unité de départ connue (`5 to cm`, `5 pommes to cm`) n'a pas
  de résultat, ni une unité inconnue à exposant (`2 m² + 50 dm² =`).
- Si une ligne avec `=` ne peut plus être évaluée, un ancien résultat est vidé ; un
  texte écrit à la main après le `=` est conservé (`Livraison = jeudi 4 février 2027`,
  `Pause = 12:30:00:00` : sans chiffre ni mot de calcul avant le `=`, c'est du texte).
- Sur plusieurs appareils, une note reçue s'affiche telle qu'elle est arrivée : ses
  résultats ne sont recalculés qu'à la prochaine modification faite sur cet appareil
  (frappe, collage, `⌘K`, passage en math) ou à l'arrivée des taux de change. Deux
  appareils qui calculent un peu autrement (taux, version de l'app) ne se réécrivent
  donc pas l'un l'autre.

### 5.3 `list`

Activez avec `list` ou `list: Courses`.

- Chaque ligne non vide est un élément ; cliquez la case en marge pour cocher.
  Un rappel, la ligne de thème et une image n'ont pas de case.
- Une ligne cochée se termine par le déclencheur (défaut `/x`, réglable).
- `# Titre`, `## Sous-titre` pour les sections ; `// texte` pour un commentaire.
- Entrée après une ligne commençant par `- ` continue la puce ; Entrée sur une puce
  vide la retire.
- `⇧⌘L` convertit n'importe quelle note : les virgules deviennent des lignes, sauf
  dans un nombre (`1,5 kg`) et sur une puce, un rappel, un thème ou une image.
  Lignes vides et retraits restent ; une note déjà en liste garde ses lignes.

### 5.4 `code`

Activez avec `code` ou `code: swift`. Police monospace, interligne serré.

### 5.5 `timer`

Activez avec `timer` ou `timer: focus`, ou via `⌘K` (« minuteur 25 min »).

- Minuteur, Chrono, Alarme ; préréglages 5 min à 1 h, réglage fin en minutes
  et en secondes (pas de 5 s).
- Alarme : sonne à une heure donnée (ligne `alarm 07:30`), demain si l'heure
  est passée. « réveille-moi à 7h30 » ou « alarme à 14h » la crée déjà armée.
- Le minuteur continue si vous changez de note ou cachez la fenêtre. Au
  lancement suivant, un minuteur ou une alarme en marche reprend, même si sa
  note n'est pas ouverte. Celui qui est arrivé au bout pendant qu'AlphaNote
  était fermée ne sonne pas après coup : le Mac le signale une fois (« … s'est
  terminé à 07:30 pendant qu'AlphaNote était fermée ») ; le téléphone l'a fait
  sonner par une notification, et s'il était éteint à ce moment, une
  notification le dit au redémarrage.
- Archiver la note ou la passer dans un autre mode arrête son minuteur, et le
  toast le dit. Un minuteur à l'arrêt reprend le réglage de la note changé sur
  un autre appareil.
- Sonnerie au choix dans Réglages › Général › Minuteur : dix sonneries
  (Minuterie, Cloche, Téléphone, Réveil, Alerte, Montre, Sonar, Cristal, Bois,
  Pulsation) ou Verre (macOS) ; ▶︎ pour écouter.
- À la fin : sonnerie en boucle jusqu'à « Arrêter la sonnerie », icône du Dock
  qui rebondit. Un Mac en veille ne sonne pas : la sonnerie part à son réveil.
- Sur le téléphone, app fermée, c'est une notification qui sonne : les
  notifications d'AlphaNote doivent être autorisées (sur Android, un message
  sous le cadran le rappelle, avec le chemin des réglages).
- Espace démarre / met en pause.
- « minuteur 25 min » depuis une note vide la transforme en minuteur ; depuis
  une note qui a du texte, un nouveau minuteur est créé et ouvert.

### 5.6 `vault` — notes sécurisées

Pour les jetons, mots de passe et autres secrets. Activez avec `vault` ou
`vault: Banque`, ou le mode « Coffre » (⌘⌥6).

- Le corps de la note est chiffré sur l'appareil (AES-256-GCM, clé dérivée du
  mot de passe maître) avant d'être enregistré ou synchronisé : Nextcloud et la
  synchro Wi-Fi ne voient que des données illisibles. Seuls le titre (la
  première ligne) et le rayon restent lisibles, dans la liste et la recherche.
- Elle se range dans un rayon comme les autres et s'y trouve même coffre fermé.
  Ouverte, elle a aussi le switch « Brut | Interprété » (§5.1).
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
  l'éditeur ; le supprimer (après confirmation) laisse le texte.
- Un enregistrement n'est jamais jeté sans le dire : il rejoint la note où il a
  commencé, même vide et même si une autre note est affichée entre-temps ;
  quitter l'app le termine d'abord. Le message de fin dit ce qui a été gardé.
  La dictée de la barre de commande attend la fin de la note vocale (un seul
  micro).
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

#### Réunions

Le bouton à côté du micro (`⌥⌘U`, menu « … » sur iPhone) enregistre une
réunion, la transcrit avec l'heure de chaque prise de parole, puis propose un
compte rendu. Préviens les participants et demande leur accord.

- **Sur Mac**, le micro et le son du Mac (Zoom, Meet, Teams, un navigateur)
  sont enregistrés sur deux pistes : « Moi » et « Les autres ». Aucun robot ne
  rejoint l'appel. macOS 14.4 est nécessaire pour le son du Mac, et demande
  l'autorisation la première fois. Un casque sépare mieux les voix.
- **Qui parle** (macOS 15 ou iPhone) : à la fin, les personnes qui partagent un
  micro ou un appel sont distinguées : « Voix 1 », « Voix 2 »… Dans la
  transcription, touche une voix pour lui donner un prénom : il la remplace
  partout, et le prochain compte rendu l'utilise. Le calcul se fait sur
  l'appareil ; la première fois, 21 Mo de modèles sont téléchargés de
  huggingface.co. Une réplique très courte peut aller à la mauvaise personne.
  Android montre et renomme les voix, mais ne les distingue pas lui-même.
- **Sur iPhone et Android**, le micro entend la pièce ; le son d'un appel ou
  d'une autre app ne peut pas être enregistré. Sur Android, le micro d'une note
  de texte ouvre un choix : « Note vocale » ou « Réunion » ; le compte rendu y
  demande un serveur JEV.
- Écris tes notes pendant la réunion : elles guident le compte rendu et ne sont
  jamais réécrites. Tu peux changer de note ou cacher la fenêtre, la réunion
  continue ; l'icône de la barre des menus devient un point rouge.
- Le son est écrit sur le disque au fil de l'eau : si l'app s'arrête, la réunion
  est terminée au lancement suivant.
- « Importer un fichier audio… » (Mac et iPhone) fait la même chose d'un enregistrement
  existant.
- **Transcription** : sur l'appareil, macOS 26 ou iOS 26 au moins ; avant, seul
  l'audio est gardé. Le modèle de chaque langue est téléchargé la première fois.
  « Transcription », sous la note, permet de chercher, de copier et de
  recommencer dans une autre langue. Une note vocale se transcrit aussi ainsi.
- **Compte rendu** : rédigé par Apple Intelligence, sur l'appareil, à la fin
  (réglable). Il s'ouvre en aperçu : rien n'est ajouté sans « Ajouter à la
  note », qui s'annule. **Relis-le** : il peut se tromper, même sur une
  décision. « Envoyer au serveur JEV », s'il est configuré, le refait en lui
  envoyant la transcription et tes notes, jamais le son.
- L'audio et la transcription suivent la note par Nextcloud. Une heure fait
  environ 15 Mo par piste.
- **Agents (MCP)**, sur Mac, désactivé par défaut (Réglages › IA › Réunions) :
  un agent comme Claude peut lister, chercher et lire tes réunions, sans rien y
  changer. Il ne voit ni les autres notes ni le coffre.

### 5.8 Rayons et tri de la liste

**Un rayon est un endroit où vont les notes**, toujours visible au-dessus de la
liste : une colonne en haut du volet sur Mac, une rangée à faire défiler sous
la recherche sur téléphone et tablette. « Toutes », puis les rayons du plus
rempli au moins rempli, puis « Sans rayon ». L'ordre ne bouge pas pendant que
tu travailles. Au-delà de huit, « Tous les rayons… » montre les autres.

- **Choisir un rayon** ne montre que ses notes (et ses archives) ; le choix est
  retenu. Sur Mac, `⌥⌘↑` / `⌥⌘↓` : rayon précédent / suivant. La recherche,
  elle, traverse toutes les notes et lit aussi le nom du rayon.
- **Nouvelle note dans un rayon** : elle y va dès la première frappe. Sur Mac,
  seulement si le volet est ouvert.
- **Ranger une note** : touche son étiquette, sous le titre ou à côté du mode.
  Dans la liste : clic droit ou appui long › « Ranger dans un rayon… », glisser
  la ligne sur un rayon (Mac), glisser vers la droite › « Ranger » (iPhone,
  iPad). « Annuler » défait le rangement pendant quelques secondes. Un rayon
  existe tant qu'une note y est : écrire un nouveau nom le crée.
- **Couleur** : chaque rayon a la sienne, la même d'office sur tous tes
  appareils. Pour en changer : clic droit (Mac) ou appui long (téléphone,
  tablette) sur le rayon, ou Réglages › Apparence › Couleurs des rayons. Ce
  choix vaut pour cet appareil, il ne se synchronise pas.
- **Étiquette pleine** : rayon choisi. **En pointillé, avec « ? »** : rayon
  seulement *proposé*, calculé sur l'appareil (aucune IA, aucun réseau) : par
  ressemblance avec les notes déjà rangées, puis d'après le vocabulaire de sept
  rayons (Cuisine, Image & son, Argent & papiers, Voyage, Loisirs, Vie perso,
  Informatique), puis d'après la forme (lignes de terminal ou de code →
  Informatique). Dans un rayon, ces notes sont à part, sous « Proposées ».
- **À sécuriser** : proposé à une note qui semble contenir un mot de passe, un
  code, une clé, un numéro de carte, de compte ou de pièce d'identité en clair.
  Reconnue sur l'appareil, par des règles qui peuvent se tromper ou en manquer.
  Le mode Coffre chiffre la note.
- Une note du coffre a un rayon comme les autres : elle garde le sien en y
  entrant, et se range même coffre fermé. Le nom du rayon n'est pas chiffré,
  comme le titre ; c'est d'après ce titre seul qu'un rayon lui est proposé.

Le rayon est à part du texte : ranger ne change ni le texte ni la date de la
note, et se synchronise sans conflit avec une modification du texte faite
ailleurs (le dernier rangement l'emporte). Une note qui n'a plus qu'un rayon
(texte vide) n'est pas une note vide : le nettoyage ne la supprime pas.

Raccourci : écris `thème : Cuisine` sur une ligne ; quand tu quittes la note
(autre note, fenêtre cachée, retour à la liste), la ligne quitte le texte et
devient le rayon. Une ligne de ce genre déjà là quand tu ouvres la note reste du
texte. Le raccourci ne vaut que dans une note de texte ordinaire : dans une
note code, calcul, liste ou minuteur, une ligne `thème : …` ou `theme: dark`
reste toujours du texte. Il ne vaut aussi que pour un nom court écrit proprement
(40 caractères au plus, sans double espace) : une phrase comme `Thème : la
liberté chez Camus, dissertation à rendre lundi…` reste telle quelle.

**Le bouton de tri** (à droite de la recherche) découpe ce qui est montré. Les
sections se replient.

- **Par date** : l'ordre habituel.
- **Par forme** : ce qu'est la note, pas son sujet — commandes et code,
  listes, liens, une seule ligne, textes longs, textes courts, calculs,
  minuteurs. Calcul local.
- **Par mois de création**.
- **Tri à faire** : ce qui est probablement à archiver ou à supprimer —
  doublons probables (même titre et même texte en entier, première ligne,
  rappels compris (le rayon ne compte pas), à la casse, aux accents et aux espaces près ; la
  plus ancienne est gardée, dans « Le reste »), minuteurs,
  liens seuls (presque rien d'autre que le lien), notes d'une seule ligne.
  Le menu « … » d'une section archive ou supprime (après confirmation) toute la section. Une note épinglée,
  sécurisée, portant une pièce jointe ou un rappel à venir n'y figure jamais.

**Ranger avec JEV…** (dans « Sans rayon ») : à ta demande seulement, le titre et
le début de ces notes sont envoyés à ton serveur JEV, qui choisit pour chacune
un rayon parmi huit (les sept ci-dessus et « À sécuriser ») et **tes propres
rayons**, qu'il reconnaît à leur nom : range une première note dans « Timers »,
et les minuteurs, comptes à rebours et alarmes sans rayon peuvent y aller. Un
nom clair donne un meilleur rangement ; vingt de tes rayons au plus sont
proposés, les plus remplis d'abord. Un rayon qui
n'existe pas encore est créé ; le texte des notes ne change pas. Une fenêtre dit
combien de notes partent et vers quel serveur avant tout envoi. Ne partent
jamais : les notes sécurisées, celles qui ont déjà un rayon, choisi ou proposé,
et celles qui semblent contenir un mot de passe ou un numéro sensible. Une note
trop vague reste sans rayon : tu peux relancer quand tu veux, par exemple après
l'avoir complétée. « Annuler » défait tout le rangement. Avec la traduction, le
résumé et la réécriture d'une note par le serveur (§5.9), c'est le seul cas où
du contenu de notes quitte l'appareil pour l'IA.

**Mise à jour (rayons hors du texte, 0.8.0).** À la première ouverture de cette
version, chaque note de texte active ou archivée (hors coffre) perd sa dernière
ligne `thème : …`, qui devient son rayon ; le premier appareil mis à jour
envoie ces notes une fois, les suivants n'envoient rien. La règle est celle du
raccourci : les notes code, calcul, liste et minuteur, et les phrases longues,
gardent leur texte intact. Attention : une note de texte ordinaire dont la
seule ligne de ce genre est `theme: dark` reçoit le rayon « dark » (c'est le
thème que la 0.7.0 lui montrait déjà). La même reprise se refait à chaque
lancement pour les notes jamais rangées (une ligne écrite entre-temps par une
0.7.0) : sur chaque appareil, elle donne le même résultat. Mets à jour tous tes appareils ensemble :
un appareil resté en 0.7.0 ne voit plus les thèmes (il montre le thème proposé)
et ne peut pas en retirer un. **N'utilise jamais « Ranger avec JEV » sur une
0.7.0** : elle réécrirait des lignes `thème : …` dans les notes, qui
remplaceraient les rayons choisis depuis. Une ligne écrite par une 0.7.0
est reprise comme rayon si elle est plus récente que le dernier rangement.

Import Apple Notes (Réglages › Synchronisation) : le dossier d'origine devient
le rayon, les dates d'origine sont gardées, les « Suppressions récentes » sont
ignorées. Relancer l'import complète les notes déjà importées, sans doublon.
Import de fichiers et de Nextcloud Notes : une **dernière** ligne `thème : X`
(celle qu'écrit l'export Markdown) devient le rayon, aux mêmes conditions que
le raccourci ; ailleurs dans le texte, une telle ligne reste du texte.

### 5.9 Demande en langage naturel (⌘K)

**Le code décide ce que fait Entrée ; les modèles ne font que suggérer.** Des
règles écrites dans AlphaNote, les mêmes sur Mac, iPhone et Android, reconnaissent
la demande et l'appliquent, sans appeler aucun modèle : un lien seul (recette),
un rappel daté, une demande d'écrire du code ou de passer la note en code, un
minuteur ou une alarme, un calcul ou une conversion, une liste, une demande
de traduire, résumer ou réécrire la note. Un mot d'appel
(« calcule », « combien », « liste », « courses », « minuteur », « alarme »,
« rappel »…) suffit ; sans lui, seule une demande qui n'est que l'heure ou la
durée (« à 20h », « 25 min »), le calcul (« 3 x 12 », « 12 km to mi ») ou les
éléments (« pain, lait, beurre ») est reconnue : « dîner chez Anne à 20h »,
« Anne arrive le 24/12 » ou « Anne, Marc, Léa viennent samedi » vont dans la
Boîte de réception. Un lien seul commence par `http(s)://` ou `www.`. La note
ouverte ne change pas la règle : la même phrase fait la même chose partout. L'IA ne
rédige que sur demande : une formule en mode math, et la traduction, le résumé
ou la réécriture d'une note (avec aperçu, ci-dessous).

- `math` : l'expression est notée dans la note, calculée par la note
  (« 12 * 8 », « 3 x 12 », « 3 × 12 € », « 1 250,50 € + 300 € », « 100 USD to EUR » :
  le résultat s'affiche dès que les taux sont chargés). Les calculs du métier
  (§5.2) sont reconnus en phrase entière, avant les rappels et sans IA :
  « 100 HT en TTC », « TVA sur 250 », « jours jusqu'au 15 mars », « dans 45 jours »,
  « combien de Go pour 90 min à 220 Mb/s », « 2 To à 400 Mo/s »,
  « 1h32m15s en images à 24 fps », « 01:00:00:00 + 00:00:10:12 à 25 fps » ; la
  phrase est notée telle quelle et la note la calcule, sans le mot d'appel
  (« calcule 100 HT en TTC » écrit `100 HT en TTC =`, « convertis 1 Go en Mo »
  `1 Go en Mo =`) ; une TVA sans taux reçoit le taux du réglage s'il n'est pas
  21 % (`100 HT en TTC (6 %) =`). Une plage horaire (« de 14h30 à 16h »,
  « 20h30 à 22h15 ») n'est pas un calcul : Boîte de réception, ou rappel avec un
  mot de rappel. « réunion dans 45 jours »
  ou « copier les rushes à 400 Mo/s » (un mot qui n'est pas un calcul) vont dans
  la Boîte de réception. Une demande en mots (« aire d'un cercle de rayon 3 »,
  « mensualité d'un prêt de 200 000 € à 3 % sur 20 ans ») devient une formule
  rédigée par l'IA (une dizaine de secondes), marquée « formule proposée par
  l'IA, à vérifier ». L'IA n'invente pas de donnée : s'il en manque une
  (« combien de temps pour rembourser 5000 € » ne dit pas combien par mois),
  rien n'est écrit et la barre dit ce qui manque. Une formule qui contient un
  nombre absent de la demande est refusée, sauf les petits entiers, les
  puissances de dix et les conversions courantes (60, 24, 1000…), que l'IA peut
  ajouter ; une demande qui écrit un nombre en lettres n'est pas contrôlée. Le
  sens de la formule n'est jamais vérifié : relis-la. Désactivable dans
  Réglages › IA.
- `list` : les éléments (« courses : pain, lait », « ajoute du beurre et des
  œufs ») s'ajoutent à la liste ouverte. Une note de texte n'est jamais
  remplacée : la liste va dans une nouvelle note. « Transforme cette note en
  liste » (ou « en liste ») convertit la note entière, chaque ligne gardée. Un
  lien de recette donne la liste de ses ingrédients (lue dans la page, sans IA).
- `timer` : crée une note minuteur / chrono / alarme (« minuteur 1h30 »,
  « sonne à 18h15 »). Un rappel daté (« rappelle-moi d'appeler le dentiste
  demain à 9h », « rappel le 24 décembre à 18h : acheter du pain ») devient une
  ligne de rappel ordinaire (`rappel 2026-12-24 18:00 : notification, sonnerie,
  vibration`) sous le texte de la tâche, dans la note si elle est vide, sinon
  dans une nouvelle note : la première ligne de la note est la tâche, et c'est
  elle que dit la notification. « dans 20 minutes sortir le linge » (la durée en
  tête de phrase) ou « rappelle-moi dans 1h30 d'appeler Marc » programme un
  rappel à l'heure dite, avec tes mots ; « dans 10 minutes » seul reste un
  minuteur. **Quand l'heure manque ou n'est pas sûre, la barre demande** au lieu
  de deviner : « rappelle-moi d'appeler Marc demain » propose 9:00, 12:00,
  18:00 et « Autre heure… » ; « demain matin » propose 8, 9 ou 10 h, « ce soir »
  18, 19 ou 20 h ; « rappelle-moi d'appeler Marc » sans jour ni heure propose
  les prochaines 9:00, 12:00 et 18:00 ; « lundi à 9h » dit un lundi avant 9 h
  propose aujourd'hui ou lundi prochain (« ce lundi » veut dire aujourd'hui,
  « lundi prochain » dans une semaine). Un choix crée le rappel (« Annuler »
  pendant 10 s) ; Échap ou « Annuler » ne crée rien et garde la demande dans la
  barre. Une alarme sans jour (« mets une alarme à 7h ») reste une
  alarme armée ; avec un jour (« alarme demain à 7h »), elle devient un rappel
  daté. « Soir » ne compte que dit avec le jour ou l'heure (« demain soir à
  8h », « 8h du soir ») : dans la tâche (« préparer le dîner de ce soir »), il
  ne change pas l'heure. Une date qu'AlphaNote ne sait pas lire (« la semaine
  prochaine ») n'est pas devinée : rien n'est programmé et la barre dit
  pourquoi. Un rappel qui se répète devient un rappel répété (§5.11) :
  « rappel chaque lundi à 9h : sport », « rappel tous les lundis et jeudis à
  20h : poubelles », « rappelle-moi toutes les 2 heures de boire de l'eau »,
  « rappelle-moi le 1er de chaque mois à 9h de payer le loyer », « rappel
  chaque 24 décembre à 9h : anniversaire de Léa », « rappel chaque jour à 7h
  jusqu'au 31 décembre : vitamines ». Sans heure (« rappel tous les jours :
  médicaments »), la barre demande l'heure et garde la répétition. Une alarme
  qui revient chaque jour ou certains jours (« réveille-moi tous les jours à
  7h », « mets une alarme chaque lundi à 7h ») est une vraie alarme répétée,
  dans une note minuteur. « Annuler » retire ce qui a été créé et le désarme.
  Seule l'échéance compte : une répétition qui fait partie de la tâche, après
  les deux-points (« rappel demain à 9h : planning de chaque semaine ») ou
  après un nom (« le planning de chaque semaine »), reste du texte.
- `code` : passe la note en mode code, quand la demande parle de la note
  (« passe cette note en code ») ou que la note est vide. AlphaNote n'écrit
  pas de code : « écris une fonction… » laisse la note telle quelle.
- **Traduire, résumer, réécrire** (la note d'où part la demande) :
  « traduis en anglais », « traduis cette note en néerlandais », « translate to
  French », « résume », « résume cette note », « résumé en 3 points »,
  « réécris plus court », « réécris plus formel », « réécris plus simple »,
  « reformule », « corrige les fautes ». La phrase entière doit être la
  demande : « je dois traduire le contrat » va dans la Boîte de réception,
  comme un mot seul ambigu (« résumé », « summary », « fix », « relis ») ;
  « résume » et « reformule » seuls restent des demandes. Pendant la saisie, la
  pastille dit `RÉDIGER ?`. Moteur : Apple Intelligence sur l'appareil d'abord
  (Mac, iPhone). Si elle échoue, l'aperçu le dit et, quand un serveur JEV est
  activé et configuré, propose « Envoyer au serveur JEV » : **rien ne part au
  serveur sans ce choix**. Avec « Rédiger d'abord avec : Serveur JEV »
  (Réglages › IA), la note part directement au serveur et Apple Intelligence
  sert de secours ; sans Apple Intelligence, le serveur configuré rédige. Sur
  Android, le serveur JEV seulement. Une réponse coupée (trop longue) ou faite
  de raisonnement seul n'est jamais proposée. **Rien n'est
  écrit à l'aveugle** : le texte rendu s'affiche dans un aperçu qui dit quel
  moteur l'a rédigé, avec « Remplacer la note », « Insérer en dessous »,
  « Copier » et « Annuler ». Le choix s'annule ensuite pendant 10 s
  (« Annuler » du toast). « Remplacer » refuse si la note a changé pendant la
  rédaction. Échap ou « Annuler » pendant la rédaction l'arrête : rien n'est
  écrit, même si la réponse arrive ensuite. Seul le texte de la note part,
  avec une consigne fixe (affichée dans Réglages › IA) ; son en-tête de mode et
  ses lignes de rappel, de thème et d'image (même une image citée dans une
  phrase) ne partent pas et restent à leur place ; une telle ligne inventée par
  le modèle est retirée, et une première ligne qui changerait le mode de la
  note (« vault », « code »…) reçoit « — » devant. L'aperçu montre exactement
  ce qui sera écrit ou copié. « Insérer en dessous » place le texte après le
  dernier paragraphe, avant les thèmes et images de la fin. Une note minuteur, une note de calcul, une note vide ou de plus de
  8 000 caractères est refusée (rien ne part, la note n'est pas coupée) ; si la
  rédaction est désactivée, la phrase va dans la Boîte de réception ; une
  note sécurisée n'est jamais lue. La demande porte sur la note entière, pas
  sur une sélection. Sans moteur : « Aucun moteur de rédaction disponible ».
  Le résultat d'un modèle peut être faux : relis-le.
- **Rien de reconnu** : la phrase est ajoutée telle quelle, en nouveau
  paragraphe, à la note **« Boîte de réception »** (créée au besoin, en texte),
  jamais à la note ouverte ni à une note sécurisée. Le toast dit « Ajouté à la
  Boîte de réception ».

**Suggestions.** Quand rien n'est reconnu, le modèle local de l'appareil peut
proposer un mode ; la note ouverte, elle, ne suggère rien. Le serveur JEV ne reçoit la phrase que si
Réglages › IA › « Envoyer à JEV les demandes non reconnues » est activé
(désactivé par défaut). Une suggestion n'est jamais appliquée seule : le toast
montre « Appliquer : LISTE » (par exemple), qui applique ce mode à la note
d'où venait la demande, puis retire la phrase de la Boîte de réception ; si
rien n'a pu être écrit, la phrase y reste et le message dit pourquoi. Annuler
ensuite remet la phrase dans la Boîte. Un bouton ne vaut que pour l'action
dont il est issu, et pas pendant une autre demande. Le toast dit la
source de la suggestion, et la raison quand le serveur JEV n'a pas répondu. Un
serveur injoignable est laissé de côté deux minutes (« Tester le serveur » le
réessaie aussitôt).

**Annuler.** Chaque action de la barre se défait pendant 10 s par le bouton
« Annuler » du toast, puis par Notes › « Annuler la dernière action de la
barre » (Mac) : le texte d'avant revient, une note créée par l'action est
supprimée, une alarme armée est désarmée, un rappel disparaît avec sa ligne.
Seules les notes que l'action a écrites sont touchées. Si l'une a changé depuis
(texte, ou titre, épingle, archive d'une note créée), rien n'est annulé et le
message le dit ; une note passée au coffre n'est plus annulable. Ce qu'il
faut pour annuler reste en mémoire seulement, jamais sur disque.

Pendant la saisie, une pastille `MODE ?` montre ce que fera Entrée, calculé par
les mêmes règles ; `BOÎTE ?` quand rien n'est reconnu (Mac et Android).

Le résultat va toujours à la note d'où la demande est partie, et ce qui y a été
tapé pendant l'attente est gardé. Échap ou ✕ pendant l'attente annule la
demande : rien n'est écrit, même si la réponse arrive ensuite. Quand rien n'est
écrit (durée illisible, donnée manquante, formule refusée), la demande reste
dans la barre pour être corrigée, et le message reste affiché le temps de le
lire.

La recherche du volet des notes montre d'abord les notes qui contiennent le
texte tapé, puis, sous « Notes proches », celles qui partagent un mot avec la
recherche (pluriel et accents ignorés), classées par similarité locale (aucun
réseau). Sans rien de proche : « Aucun résultat ».

### 5.10 Rappels

Un rappel est une ligne de la note :

```
rappel 2026-12-24 18:00 : notification, sonnerie, vibration
```

- Date `AAAA-MM-JJ`, heure `HH:MM` sur 24 h, puis les natures :
  `notification`, `sonnerie`, `vibration`. Une date ou une heure qui n'existe
  pas (`2026-02-30`, `24:00`) est ignorée, sur tous les appareils.
- Pour l'ajouter : « Rappel… » dans le menu de la note (Mac, Android), ou une
  demande ⌘K (« rappelle-moi d'appeler le dentiste demain à 9h », « dans 20
  minutes sortir le linge », voir §5.9). Par défaut, un rappel sonne, vibre et
  notifie (la vibration reste écrite sur Mac, où elle ne sert pas, pour le
  téléphone).
  Effacer la ligne annule le rappel. Une note sécurisée n'a pas de rappel.
- La notification dit « Rappel de 18:00 » et s'affiche même si AlphaNote est
  fermée. Ses mots (le titre de la note) n'y figurent que si le réglage
  « Afficher le texte des rappels sur l'écran verrouillé » est activé
  (désactivé par défaut) : Mac, Réglages › Général › Rappels ; iPhone et
  Android, Réglages › Minuteur et rappels. Désactivé, la notification s'appelle
  « Rappel AlphaNote » partout : écran verrouillé, centre et historique des
  notifications, appareil déverrouillé, et aussi la notification « manqué »
  d'Android ; il faut ouvrir AlphaNote pour lire les mots. Le même réglage
  cache le titre de la note dans la notification de fin d'un minuteur ou d'une
  alarme (iPhone et Android). Sur Android, un rappel dont l'heure passe pendant que
  le téléphone est éteint est signalé une fois, sans sonnerie, au redémarrage.
- Chaque appareil programme ses propres alertes à partir du texte de la note :
  un rappel écrit sur le Mac sonne aussi sur le téléphone après la
  synchronisation, et un rappel effacé ou une note supprimée ailleurs ne sonne
  plus.
- Sonnerie : sur Android, celle choisie pour les minuteurs ; sur Mac et
  iPhone, celle-ci quand AlphaNote est ouverte, sinon le son de notification
  du système. Vibration : Android seulement (le Mac et l'iPhone l'ignorent).
- Changement d'heure : une heure sautée au passage à l'heure d'été (02:30)
  sonne une heure plus tard (03:30) ; une heure vécue deux fois au passage à
  l'heure d'hiver sonne la première fois. En voyage, le rappel suit l'heure
  locale du nouveau fuseau.
- Les notifications d'AlphaNote doivent être autorisées (Réglages Système ›
  Notifications sur le Mac ; demandé au premier rappel sur Android) : si elles
  sont refusées, un message le dit quand le rappel est ajouté. Android 12 :
  sans l'accès « Alarmes et rappels », le rappel peut arriver avec quelques
  minutes de retard.
- iPhone : les rappels des notes (écrits ici ou sur un autre appareil)
  s'affichent ; le menu « Rappel… » n'y existe pas encore.

### 5.11 Rappels et alarmes répétés

- Une ligne de rappel peut se répéter : la répétition suit les natures.

      rappel 2026-12-21 07:00 : notification, sonnerie, vibration, chaque jour
      rappel 2026-12-21 20:00 : notification, chaque lundi et jeudi, jusqu'au 2027-06-30

  Répétitions : `chaque jour`, `tous les 2 jours`, `chaque semaine`, `chaque
  lundi et jeudi`, `chaque mois`, `chaque année`, `toutes les heures`,
  `toutes les 2 heures`, `toutes les 30 minutes` (15 minutes au moins) ; puis,
  si on veut, `jusqu'au AAAA-MM-JJ`. La date de la ligne est la première fois ;
  elle ne change jamais.
- `chaque mois` le 31 sonne le dernier jour des mois plus courts (30 avril,
  28 février) ; `chaque année` le 29 février sonne le 28 les autres années.
  `toutes les N heures` compte des heures vraies, même la nuit du changement
  d'heure.
- La notification d'un rappel répété a un bouton **Arrêter** : il retire la
  répétition de la ligne, dans la note ; après la synchronisation, aucun
  appareil ne la fait plus sonner. Effacer les mots de la répétition fait
  la même chose.
- Mac et iPhone programment les 30 prochains jours (50 fois au plus par
  ligne ; un rappel annuel, même lointain, est programmé tout de suite), et
  complètent en rouvrant l'app, à la synchronisation, et sur le Mac à l'heure
  due. Sur iPhone, les rappels simples passent toujours avant les répétés
  (50 places au total) ; Android
  arme la prochaine fois, puis la suivante quand elle sonne. Téléphone éteint
  une semaine : seule la dernière fois manquée est signalée.
- Une alarme répétée est une note minuteur avec une ligne « répéter » sous
  l'heure :

      timer: Réveil
      alarm 07:00
      répéter : chaque jour

  (ou `répéter : chaque lundi et jeudi`).

  Elle est armée d'elle-même sur chaque appareil (au lancement et à la
  synchronisation) et se réarme après chaque sonnerie ; couper le son ne la
  désarme pas. La désarmer à la main (ou la remettre à zéro) la laisse
  désarmée sur cet appareil tant que ses lignes ne changent pas. Pour
  l'arrêter partout : « Arrêter la répétition » sur la notification (iPhone,
  Android) ou effacer la ligne « répéter ».
- Archiver une note arrête ses rappels et son alarme répétés ; la désarchiver
  les fait reprendre.
- Un appareil resté en version 0.7.0 fait sonner un rappel répété une seule
  fois, à sa date ; il lit une alarme répétée comme une alarme simple à cette
  heure, à armer soi-même, et garde la ligne « répéter » telle quelle.

### 5.12 Images et texte reconnu

- Ajouter une image : sur Mac, coller (`⌘V`) une image ou un fichier image,
  la glisser dans la note, ou Notes › Ajouter une image… (nouveau : jusqu'ici le
  Mac ne montrait pas les images) ; sur iPhone, « Ajouter une image » du menu
  de la note, ou Coller ; sur Android, « Ajouter une image » du menu de la
  note. Les images s'affichent en vignettes sous l'éditeur ; sur Mac, un clic
  l'ouvre, le menu contextuel la montre dans le Finder ou la retire.
- Son texte est reconnu **sur l'appareil** (Vision d'Apple sur Mac et iPhone,
  ML Kit embarqué dans l'app sur Android), en arrière-plan, puis écrit sous
  la note comme une transcription vocale, juste au-dessus des images :

  ```
  Texte de l'image :
  > Facture 42
  > Total 120 €
  ```

  Chaque ligne est précédée de `>` : un texte lu sur une photo ne crée jamais
  par accident un rappel, un thème, un en-tête de mode ou une pièce jointe. Il
  devient du texte ordinaire (modifiable, cherchable, synchronisé).
- Une image sans texte n'ajoute rien. Si l'image est retirée pendant la
  lecture, le texte est jeté ; le texte tapé entre-temps est gardé.
- « Retirer le texte » dans le message qui suit retire le texte reconnu
  (s'il n'a pas été modifié). Si un message de la barre ⌘K est encore
  affiché, le bouton s'y ajoute, à côté de son « Annuler ».
- Plusieurs images à la fois : 10 au plus (le message dit combien sont
  laissées de côté), ajoutées et lues l'une après l'autre, leurs textes dans
  l'ordre des images ; un fichier de plus de 50 Mo est refusé. Glisser un
  fichier qui n'est pas une image (PDF, vidéo) dans une note ne fait rien.
- Langue : détectée par Vision (français, anglais, néerlandais d'abord).
- Réglage « Reconnaître le texte des images » (activé par défaut) : Réglages ›
  Général sur Mac, › Notes sur iPhone et Android. Rien n'est envoyé.
- Pas d'image, donc pas de texte reconnu, dans une note sécurisée (l'image y
  resterait en clair) ni dans une note minuteur (un texte lu pourrait changer
  son réglage). Une note devenue l'une ou l'autre pendant la lecture ne reçoit
  rien.
- Les transcriptions des notes vocales sont nettoyées de la même façon, sans
  `>` : une ligne dictée qui se lirait comme un rappel, un thème, un en-tête de
  mode ou un réglage de minuteur reçoit « — » devant (`— rappel 2026-…`) et
  reste du texte.

## 6. Réglages

### 6.1 Général

- Raccourci global : activé, combinaison (cliquez le champ puis appuyez).
  Le raccourci est physique : l'étiquette suit la disposition du clavier. Une
  combinaison déjà prise par une autre app est refusée (ligne rouge sous le
  champ) et l'ancienne reste active. Sans modificateur, seules les touches F1 à
  F20 sont acceptées.
- Toujours au premier plan.
- Afficher dans le Dock / dans la barre des menus (l'un des deux reste actif).
- Supprimer les notes vides à la fermeture.
- Minuteur : sonnerie de fin (voir §5.5).
- Calculs : « TVA de ⌘K », le taux que la barre ⌘K écrit dans une nouvelle ligne
  `HT en TTC`, `TTC en HT` ou `TVA sur` quand il n'est pas 21 % (de 0 à 100 % ;
  voir §5.2). Une ligne sans taux écrit se calcule toujours à 21 % : le réglage
  ne change pas les lignes déjà écrites. Le taux est pris à la validation (Entrée
  ou sortie du champ) ; un texte invalide revient au taux enregistré. L'écriture
  des nombres (virgule ou point) suit la langue du système, sans réglage. Sur
  iPhone : Réglages › Notes ; sur Android : Réglages › Notes.
- Images : « Reconnaître le texte des images » (activé par défaut, voir §5.12).

### 6.2 Apparence

- Thème : Système / Clair / Sombre (appliqué à toutes les fenêtres).
- Couleurs : six thèmes coordonnés (Encre & or par défaut, Corail, Sauge, Lavande, Framboise, Bleu nuit). Chacun change l'accent (contours, cases, curseur), sa couleur complémentaire (nouvelle note, épingles, ⌘K, liens, résultats) et la teinte des fonds, de jour comme de nuit. L'icône du Dock prend la couleur du thème pendant que l'app tourne ; celle du Finder reste corail. Sur Android, l'icône de lancement suit aussi.
- Couleurs des rayons : une ligne par rayon, douze pastels au choix (§5.8).
- Taille du texte : 10 à 24.
- Déclencheur « coché » ; raccourci « Convertir en liste ».

### 6.3 Synchronisation

- Nextcloud : activation, serveur, utilisateur, mot de passe d'application,
  intervalle, test, sync manuelle. Le mot de passe tapé est gardé dans le
  trousseau dès que la synchro est activée, que le champ est validé (Entrée)
  ou que la page est quittée.
- Réseau local : synchro Wi-Fi directe avec un téléphone (voir 7.3).
- Imports : Nextcloud Notes (dossier .md/.txt) et Apple Notes.

### 6.4 IA

- Ce que fait Entrée dans la barre ⌘K est décidé par les règles d'AlphaNote ;
  aucun modèle ne décide (§5.9).
- Suggestions pour une demande non reconnue : le petit modèle embarqué, sur
  l'appareil ; le serveur JEV seulement avec « Envoyer à JEV les demandes non
  reconnues » (désactivé par défaut).
- Serveur JEV (désactivé par défaut, facultatif).
- Rédaction de formules : Apple Intelligence sur l'appareil quand il est
  disponible (Mac M1 ou plus récent, iPhone 15 Pro ou plus récent), sinon le
  serveur JEV s'il est configuré. Avec les deux, « Rédiger d'abord avec »
  choisit lequel essaie en premier ; l'autre sert de secours. Par défaut,
  Apple Intelligence : la demande reste sur l'appareil. Sur Android, seul le
  serveur JEV rédige.
- Rédaction (traduire, résumer, réécrire) : activée par défaut ; même ordre
  de moteurs que les formules (Apple Intelligence d'abord, JEV ensuite ; sur
  Android, JEV seulement, si l'IA est activée et un serveur configuré). Les
  quatre consignes envoyées au moteur sont affichées telles quelles.
- URL du serveur, délai. « Tester le serveur » envoie une demande dont la
  réponse est connue (« minuteur 5 minutes » doit donner `timer`) ; « Tester
  une formule » fait rédiger une formule par le serveur (7 à 20 s). Les deux
  testent ce qui est saisi, même pas encore enregistré.
- Jeton d'accès (ID et secret) : pour un serveur publié derrière Cloudflare Access
  (ex. `https://jev.cobaltfilms.be`), joignable sans VPN. Le secret reste dans le
  trousseau. Vide pour un serveur du réseau local ou de Tailscale.
- Transparence : le schéma exact envoyé est affiché (un champ `mode`, enum),
  ainsi que les instructions du rangement par rayon et celles des formules.
- Réunions : compte rendu automatique (activé), consignes données au moteur,
  lecture par un agent (Mac, désactivée).
- « Moteurs en service » dit qui décide (les règles), qui suggère et qui rédige
  vraiment : sans URL, ou sans « Envoyer à JEV les demandes non reconnues »,
  c'est le modèle local qui suggère.
- « Journal des demandes ⌘K (local) » (désactivé par défaut), pour mesurer les
  règles sur de vraies phrases : chaque demande ⌘K est notée dans un fichier
  privé de l'app (`command-journal.json` ; Mac et iPhone : dossier
  Application Support d'AlphaNote, exclu des sauvegardes ; Android : stockage
  privé hors sauvegarde) — la phrase, ce que la règle en a fait (règle, Boîte
  de réception, suggestion et sa source, question d'heure, rédaction) et votre
  choix ensuite (Appliquer, Annuler). Jamais dans la base des notes, jamais
  synchronisé, jamais envoyé ; jamais une demande faite depuis une note du
  coffre. Le nombre de demandes notées est affiché ; « Exporter… » crée un
  fichier JSON (à donner pour régler la barre), « Effacer le journal » le
  vide. 5 000 demandes au plus (les plus anciennes partent). Il se coupe tout
  seul 21 jours après son activation, et une ligne le dit ; les demandes
  notées restent jusqu'à l'effacement. Les 21 jours se comptent sur l'horloge
  de l'appareil : l'avancer le coupe plus tôt, la reculer le prolonge ; une
  date d'activation perdue le coupe. Un fichier de journal illisible n'est
  jamais écrasé : il est mis de côté (`command-journal.json.bak`) et effacé
  avec le journal.

### 6.5 Coffre

- Fermeture automatique après 1 minute à 1 heure sans usage ; « Verrouiller
  maintenant ».
- « Oublier le mot de passe sur cet appareil » : les notes sécurisées restent
  chiffrées, il faudra ressaisir le mot de passe maître pour les lire ici.

### 6.6 Mises à jour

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

### 6.7 Avancé

- Dossier de la base : affichage, déplacement (copie + relance), Finder.
- Export JSON (toutes les notes actives, au format de la synchronisation) et Markdown (un fichier par note, dans un nouveau dossier « AlphaNote export <date> » : un fichier existant n'est jamais remplacé). Le rayon d'une note de texte y est écrit en dernière ligne, `thème : X` (avant les pièces jointes) : le fichier se réimporte tel quel. Une note code, calcul, liste ou minuteur n'a pas cette ligne (l'import la laisserait dans son texte) : son rayon n'est que dans le JSON. Le JSON le porte dans `shelf` et `shelfUpdatedAt`.

## 7. Synchronisation Nextcloud

### 7.1 Pré-requis

- URL Nextcloud en `https://` (une adresse `http://` est refusée, sauf
  `localhost`), identifiant, mot de passe d'application.

### 7.2 Détails techniques

- Dossier distant `AlphaNote/notes/`, un JSON par UUID (le `manifest.json`
  écrit à côté n'est lu par aucune app : il sert à qui parcourt le dossier).
- Sync toutes les N minutes, 30 s après une modification locale, et au lancement.
- Sur iPhone, iOS suspend l'app peu après sa sortie : une modification en attente part alors tout de suite, dans le temps qu'iOS accorde (une trentaine de secondes) ; sinon elle part au retour dans l'app.
- Les notes distantes dont l'ETag n'a pas changé ne sont pas re-téléchargées.
- Conflit : `updatedAt` le plus récent gagne, puis `lastModifiedByDeviceId`.
- Le rayon (`shelf`, `shelfUpdatedAt` dans le JSON) se fusionne à part : le
  rangement le plus récent gagne ; ranger une note ne change ni son texte, ni
  `updatedAt`, ni l'appareil. Un fichier écrit par une 0.7.0 n'a pas ces clés :
  le rayon d'ici est gardé, et la note repart une fois pour la remettre dans
  le fichier (en Wi-Fi, rien ne repart vers un Mac en 0.7.0).
- Suppressions propagées ; tombstones purgés après 30 jours.
- Une note sécurisée ne part que chiffrée : si son texte ne l'est pas encore
  (coffre fermé), elle reste sur l'appareil et l'état de la synchro le dit.

### 7.3 Synchronisation Wi-Fi avec un téléphone

- Sur le Mac : Réglages › Synchronisation › Réseau local, « Synchroniser sur
  le réseau local ». La ligne d'état dit si le Mac est annoncé sur le Wi-Fi ;
  si macOS a refusé l'accès au réseau local, autorisez AlphaNote dans
  Réglages Système › Confidentialité et sécurité › Réseau local.
- « Appairer un téléphone » affiche un code de 16 caractères, valable
  5 minutes et une seule fois ; à recopier sur le téléphone (Réglages › Mac
  sur le Wi-Fi). Après 5 codes faux, il est annulé : générez-en un nouveau.
- Ensuite, le téléphone synchronise au lancement, toutes les 2 minutes et
  après une modification, tant que les deux appareils sont sur le même réseau.
- **Après la mise à jour depuis la 0.6.2** : l'ancienne synchro Wi-Fi n'était
  pas chiffrée ; ses appairages sont effacés des deux côtés. Appairez de
  nouveau (AlphaNote à jour sur le Mac et sur le téléphone). Le Mac le dit une
  fois dans la fenêtre des notes, le téléphone une fois dans sa liste.
- Limites : le texte des notes seulement (les images et notes vocales passent
  par Nextcloud) ; « Retirer » dans les réglages du Mac révoque un téléphone.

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

- **Raccourci muet** : vérifiez Réglages › Général ; une ligne rouge sous le
  champ dit si une autre app utilise déjà la combinaison.
- **Sync en erreur** : « Tester la connexion » ; vérifiez le WebDAV
  (`remote.php/dav/files/<utilisateur>/`).
- **« Nextcloud doit être en https:// »** : depuis la version qui suit la
  0.6.2, une adresse `http://` est refusée (le mot de passe d'application et
  les notes circuleraient en clair). Activez HTTPS sur le serveur (certificat
  Let's Encrypt, ou le proxy de votre box), puis saisissez l'adresse en
  `https://`.
- **Le téléphone ne trouve plus le Mac** : vérifiez la ligne d'état sous
  « Synchroniser sur le réseau local » ; après la mise à jour depuis la 0.6.2,
  appairez de nouveau (voir 7.3).
- **Devise `…`** : taux en cours de chargement, ou pas de réseau.
- **Base introuvable** : Réglages › Avancé › Afficher dans le Finder. Si le dossier
  choisi est inaccessible au lancement (disque pas encore monté), AlphaNote le
  dit : « Réessayer » une fois le disque monté, ou le dossier par défaut pour
  cette session seulement (le réglage est gardé). Un dossier qui ne reviendra
  pas s'oublie avec « Toujours utiliser le dossier par défaut ». Pendant ce
  repli, les rappels et minuteurs des autres notes ne sont pas retirés. Si la base ne s'ouvre pas du
  tout, AlphaNote le dit aussi sans toucher au fichier ; en continuant, rien de
  la session n'est conservé et la synchronisation reste arrêtée.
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
  l'appareil quand la langue le permet, sinon de la même façon. Sur Mac et
  iPhone, les **réunions** ne sont transcrites que sur l'appareil.
- **Agent MCP** (Mac, si activé) : ce qu'un agent lit de vos réunions part chez
  son fournisseur (Anthropic pour Claude).
- **Serveur JEV** (si activé, votre serveur) : la phrase d'une demande `⌘K`
  qu'aucune règle ne reconnaît, seulement avec « Envoyer à JEV les demandes non
  reconnues » ; en mode math, la phrase d'une formule à rédiger (selon
  « Rédiger d'abord avec ») ; quand vous demandez de traduire, résumer ou
  réécrire une note et que le serveur rédige, le texte de cette note (sans
  son en-tête ni ses lignes de rappel, de thème ou d'image) et la consigne
  fixe ; la transcription d'une réunion et vos notes, seulement si vous touchez
  « Envoyer au serveur JEV ». Jamais une autre demande reconnue par une règle, ni un lien seul. **Ranger avec JEV**
  (à votre demande, après une fenêtre qui dit combien de notes et vers quel
  serveur) : le titre et les 700 premiers caractères de chaque note sans
  rayon (et, pour un minuteur, son type), et le nom des rayons que vous avez
  créés, sauf ceux qui ne contiennent que des notes sécurisées. Jamais une note sécurisée, ni une note qui semble contenir un mot de
  passe ou un numéro sensible (reconnue sur l'appareil).
- **Lien de recette** (mode list) : la page est téléchargée depuis son site,
  qui voit alors votre adresse IP.
- **Taux de change** (mode math, devises) : le code de la devise, vers
  Frankfurter puis open.er-api.com en repli ; aucun contenu de note.
- **Mises à jour** : au lancement et à la demande, lecture de `appcast.json`
  sur GitHub (raw.githubusercontent.com), puis téléchargement de la version
  depuis github.com si vous l'acceptez. GitHub voit votre adresse IP.
- Restent sur l'appareil : la recherche (sémantique comprise), les règles de
  la barre ⌘K, la Boîte de réception, l'historique d'annulation (en mémoire),
  les suggestions du modèle local, les rayons proposés, la recherche de données sensibles, la rédaction de
  formules, les traductions, résumés et réécritures par Apple Intelligence,
  le texte reconnu dans les images (Vision ; ML Kit embarqué sur Android,
  dont l'envoi de statistiques d'usage à Google est coupé dans l'app) et le journal des demandes ⌘K.

## 11. Support

- Menu `Aide` › `Aide AlphaNote`, ou `⇧⌘H`.
