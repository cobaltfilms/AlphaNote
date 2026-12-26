# Refonte de l'IA d'AlphaNote : proposition

État : proposition, à décider. Rien de ce qui suit n'est construit, sauf les réparations
de la section 3. Les décisions qui te reviennent sont regroupées en section 7.

D'où vient ce texte : quatre propositions indépendantes, chacune vue sous un angle
différent (valeur au quotidien, noyau déterministe, tout sur l'appareil, serveur et
mesure). Trois juges les ont ensuite évaluées : faisabilité, respect du contrat IA et
sécurité, valeur pour l'utilisateur.

- Les trois juges classent premier l'angle « valeur au quotidien » (7,5, 8 et 7,5 sur 10).
- L'angle « noyau déterministe » arrive deuxième (7 à 7,5).
- La proposition ci-dessous garde le premier, avec les meilleures pièces du deuxième.

Une réserve vaut pour tous les chiffres de ce document. Ils viennent de phrases
synthétiques écrites par les agents, jamais de tes vraies demandes : l'app n'en garde
aucune trace.

---

## 1. Pourquoi l'IA semble ne pas marcher

Le serveur n'est pas en cause. Testé sur le réseau local, JEV range 32 demandes sur 32,
classe 8 notes sur 8 et rédige 16 formules sur 16. Le problème vient de la question qu'on
lui pose et de ce que l'app fait ensuite de la réponse.

1. **Le chemin par défaut est le plus faible.** Le routage par JEV est désactivé par
   défaut. Sans lui, une demande passe par le classifieur embarqué (Core ML), puis par
   des mots-clés. Mesures sur 40 demandes naturelles :
   - les mots-clés en envoient 23 vers « plain », soit « Aucun mode appliqué » : le
     texte est jeté ;
   - le classifieur en envoie 5 vers « plain » et en laisse 11 sous son seuil ;
   - « rappelle-moi demain à 9h d'appeler Marc » devient un minuteur : une alarme est
     armée et les mots sont perdus.
2. **La barre pose la mauvaise question.** Elle demande « lequel des cinq modes ? » au
   lieu de « que fera Entrée ? ». Quatre besoins n'ont aucune intention qui leur
   corresponde : un rappel, un ajout à une autre liste, une recherche de note, une
   commande de note.
3. **Les actions détruisent du texte, sans aperçu.**
   - Une demande de liste remplace toute la note ouverte.
   - Un calcul ajoute « math: Calcul » en tête et change le mode de la note.
   - « code » change seulement l'étiquette de la note.
   - Un minuteur perd les mots de la demande.
   - Rien ne s'annule.
4. **Le résultat s'applique à une copie périmée.** La note est copiée avant l'attente
   réseau, puis réécrite après : ce que tu as tapé entre-temps est écrasé.
5. **On ne sait pas ce qui se passe.**
   - Le seul retour est un message de 4 secondes.
   - Fermer la barre pendant la dictée envoie la demande.
   - Le champ reste bloqué jusqu'à 20 s (délai JEV) ou 60 s (formules), sans moyen
     d'annuler.
   - Une panne de JEV ne s'affiche que dans certains cas.
6. **Les formules passent par le mauvais moteur d'abord.** Apple Intelligence est
   interrogé en premier, et JEV seulement si Apple échoue. Pour « secondes dans une
   semaine », Apple répond 60*60*7, faux mais calculable, et cette réponse l'emporte. Le
   garde-fou « pas de nombre inventé » ne voit pas un facteur manquant.
7. **La recherche « sémantique » ajoute du bruit.** C'est un sac de mots haché sur 64
   cases. Sur 24 notes de test, les 47 résultats ajoutés étaient tous hors sujet.
8. **La calculatrice ne connaît pas les unités du métier** : débit × durée, taille de
   fichiers, images par seconde, timecode, durées. Ces questions retombent sur l'IA de
   formules, lente et peu fiable.
9. **Les mots-clés ont des bugs.**
   - « dans 20 minutes sortir le linge » est lu comme une conversion : « 20 m in utes ».
   - Le pluriel « minutes » n'est pas reconnu.
   - « 3 x 12 » est refusé.

---

## 2. Le principe : du code décide ce que fera Entrée, et le montre avant

- **Une grammaire déterministe reconnaît les commandes.** Ce sont des règles écrites
  dans le code, qui donnent le même résultat à chaque fois. Elles sont identiques en
  Swift et en Kotlin, et vérifiées par le même fichier d'exemples (entrée → résultat
  attendu), lu par les tests des deux plateformes.
- **Une ligne sous le champ montre le plan avant Entrée**, par exemple :
  `Rappel · lun. 09:00 · « appeler le labo »`. C'est la même fonction qui affiche le plan
  et qui agit, et elle répond en quelques microsecondes.
- **Ce qui n'est pas reconnu est noté tel quel**, jamais jeté.
- **Entrée ne fait qu'ajouter.** Elle n'écrit jamais par-dessus une note, elle travaille
  sur la note relue au moment d'appliquer, et « Annuler » reste proposé pendant 10 s.
- **Les modèles (JEV, modèle local, Apple) ne décident jamais ce que fait Entrée.** Ils
  proposent au plus une suggestion, une petite pastille sous le champ qu'on accepte
  avec Tab. Ils ne renvoient qu'une intention choisie dans une liste fermée, jamais de
  texte. Le code agit ensuite sur tes propres mots.
- **Calculatrice d'abord, IA en dernier.** Les formules restent la seule exception
  rédigée par l'IA.
- **IA coupée, tout marche**, sauf les suggestions et la rédaction de formules.

C'est une lecture plus stricte du contrat « JEV classe seulement ». Aujourd'hui, l'IA
choisit le mode et le code l'applique. Demain, le code choisit et l'IA suggère. Ce
changement de règle te revient (décision 1).

**Ce que vaut l'idée, en chiffres.** Une grammaire prototype de 242 lignes a obtenu :

| Jeu de phrases | Résultat |
|---|---|
| Jeu de mise au point | 40/40 |
| Jeu mis de côté (même auteur, donc optimiste) | 30/30 |
| Jeu écrit pour la piéger | 20/35 |

Sur les 15 échecs du dernier jeu, 11 se rabattent sans dégât sur « noter tel quel ».

Faire décider le modèle Apple à la place de la grammaire ferait passer les actions
fausses de 4 à 11 sur ce jeu. En simple suggestion, il en rattrape 9 d'un appui sur Tab.
Mais sur des phrases à simplement noter, il se trompe chaque fois : bon 9 fois sur 21
au total.

---

## 3. Ce que la passe de réparation a déjà changé

Ces réparations restent dans les cinq modes actuels : aucune nouvelle action, aucun
nouveau moteur. Elles valent sur macOS, iOS et Android, chacune avec ses tests, et sont
intégrées au projet (non commitées).

- **Une demande de liste ne remplace plus jamais une note de texte, de calcul ou de
  code.** Les éléments vont dans la note si c'est déjà une liste, sinon dans une
  nouvelle note liste. « transforme cette note en liste » convertit la note en gardant
  chaque ligne.
- **Le résultat s'applique à la note relue après l'attente.** Ce que tu as tapé
  entre-temps est gardé. Une note supprimée ou passée au coffre entre-temps n'est pas
  touchée.
- **Texte et panne restent visibles.** La barre ne se ferme et ne se vide que si une
  note a été écrite ; sinon la demande reste dans le champ avec la raison. Une panne de
  JEV est signalée même quand le modèle local a répondu.
- **Dictée et annulation.**
  - Fermer la barre ou appuyer sur Échap pendant la dictée n'envoie rien.
  - Échap ou ✕ annule une demande en cours (« Demande annulée : rien n'est écrit »), et
    le champ n'est plus bloqué pendant l'attente.
  - Un serveur injoignable est ignoré pendant 2 minutes.
  - Sur Mac, chaque erreur de dictée a son message.
- **Rappels.** Un nouvel analyseur déterministe lit le jour, l'heure et les mots de la
  demande. Il est identique en Swift et en Kotlin, et vérifié par 69 exemples communs
  (`docs/vectors/reminder-requests.json`).
  - « rappelle-moi demain à 9h d'appeler Marc » devient un rappel daté avec son texte,
    et non plus une alarme au prochain 9 h.
  - Une alarme sans jour reste une alarme.
- **Calculs.**
  - « 3 x 12 » est accepté.
  - Une conversion de devises sans taux en mémoire est écrite comme ligne de
    conversion, et le résultat s'affiche dès que les taux arrivent. Elle ne part plus
    vers l'IA de formules.
  - « minuteur 1h30 » donne 90 minutes.
- **« code ».** Une demande d'écrire du code ne change plus l'étiquette de la note ; la
  barre dit qu'AlphaNote ne le fait pas.
- **Recherche.** Une note n'est proposée comme « note proche » que si elle contient un
  mot de la recherche, et « Aucun résultat » s'affiche quand rien ne correspond. Le
  hachage sur 64 cases reste derrière ce filtre ; l'étape 7 le remplace.
- **Réglages.**
  - L'affichage ne lit plus le trousseau et ne parcourt plus toutes les notes.
  - Le jeton d'accès s'enregistre avec un bouton, et un refus du trousseau s'affiche.
  - « Tester le serveur » vérifie vraiment le routage, et « Tester une formule » la
    rédaction.
- **Formules : un nouveau réglage, « Rédiger d'abord avec ».**
  - On y choisit Apple Intelligence (sur l'appareil) ou le serveur JEV ; il apparaît
    quand les deux sont disponibles.
  - **Par défaut, l'appareil reste premier**, comme avant. L'autre moteur sert de
    secours, et un serveur injoignable renvoie à l'appareil.
  - Les formules d'Apple passent désormais le même contrôle que celles du serveur.
  - Le test en direct d'Apple Intelligence ne tourne plus que sur demande.
  - Le choix par défaut te revient (décision 3).
- **Sécurité des échanges avec JEV.**
  - La règle du http est la même sur les trois plateformes : http seulement vers le
    réseau local (boucle locale, plages privées, Tailscale, noms en .local), https
    partout ailleurs. Un fichier d'exemples commun la fixe pour Swift et Kotlin.
  - Un test échoue si le code cite le modèle Apple « Private Cloud Compute ».
  - Pour chaque fonction qui parle à JEV, les tests vérifient la requête exacte, et
    qu'aucune note du coffre ni aucun brouillon n'y figure.
  - Un refus du trousseau n'est plus retenu comme « pas de jeton » : la requête suivante
    relit le trousseau, et le refus s'affiche.
  - En cours dans la dernière vague : une redirection du serveur vers http ou vers un
    autre hôte ne recevra plus le jeton d'accès.
- **Rappels et alarmes, suite.**
  - « 3h de l'après-midi » donne 15:00 ; « wake me in 20 minutes » donne un minuteur.
  - Une demande qui se répète (« tous les jours à 7h », « chaque lundi ») devient un
    rappel répété, ou une alarme répétée pour « réveille-moi tous les jours à 7h »
    (décision 14, codée le 21 décembre 2026 : docs/RAPPELS-REPETES.md). Le mot
    « chaque » dans le texte du rappel ne compte pas.
  - Un rappel manqué pendant que le téléphone était éteint est signalé.
- **Un lien seul** dans la barre ne passe plus par le modèle local : la règle des
  mots-clés en fait une liste. JEV répond encore en premier : le mettre après la règle
  est une décision.

---

## 4. Feuille de route proposée, dans l'ordre

Chaque étape tient seule, sur les trois plateformes, avec ses tests.

| Étape | Contenu | Taille |
|---|---|---|
| 1. Sécurité | Ce que la section 3 ne couvre pas encore : un calcul ajoute une ligne, sans « math: Calcul » ni changement de mode ; « code » n'est plus qu'une commande explicite ; la barre refuse les notes du coffre, y compris quand elle vise une autre note par son titre | S |
| 2. Annuler et interrompre | Détail ci-dessous | M |
| 3. Calculatrice d'abord | Détail ci-dessous | M à L |
| 4. Grammaire de commandes et ligne de plan | Détail ci-dessous | L |
| 5. Rappels en langage courant | Détail ci-dessous | M |
| 6. Ajouter à une liste, commandes de note | Détail ci-dessous | M |
| 7. Une recherche qui trouve | Détail ci-dessous | M |
| 8. Suggestions des modèles | Seulement après les décisions 2 et 5. Détail ci-dessous | M |
| 9. Transparence | Détail ci-dessous | S à M |

**2. Annuler et interrompre**
- Chaque action de la barre garde de quoi se défaire : par exemple, retirer exactement
  les lignes ajoutées si elles n'ont pas changé, ou supprimer une note créée tant qu'elle
  est intacte.
- « Annuler » refuse si la note a changé depuis, et désarme les minuteurs et les rappels
  que l'action avait créés.
- On le trouve dans un message de 10 s et dans un article de menu, pas sur ⌘Z (réservé à
  l'éditeur) ni sur ⌘⇧Z (Rétablir sur Mac).
- Cet historique vit en mémoire seulement : sur disque, il laisserait du texte de note
  hors du format scellé du coffre.
- Échap annule une demande en cours et garde le brouillon. Le champ n'est plus jamais
  bloqué.
- Un client JEV unique :
  - il lit la configuration une fois ;
  - chaque fonction a un délai total ;
  - un état « JEV hors ligne » reste visible après une panne ;
  - la cause d'un échec est nommée.
- Sur Android, une requête bloquante ne s'annule pas : le transport doit être réécrit.
- Il faut un message avec bouton d'action sur les trois interfaces, qui n'existe pas
  aujourd'hui.

**3. Calculatrice d'abord**
- « x » et la change déterministe sur Mac sont déjà faits (section 3).
- Unités de temps dans le convertisseur.
- Un moteur d'unités pour le métier :
  - « combien de Go pour 90 min à 220 Mb/s » → 148,5 Go ;
  - « 2 To à 400 Mo/s » → 1 h 23 min 20 s ;
  - « 1h32m15s en images à 24 fps » → 132 840 images ;
  - le timecode (non-drop d'abord) ;
  - « jours jusqu'au 15 mars ».
- Ces unités fonctionnent aussi dans une note math.
- Il n'existe pas de calcul sur les unités composées à étendre : c'est un vrai chantier.
- La formule rédigée s'insère après un aperçu, avec l'origine de chaque nombre.
- **Fait le 21 décembre 2026 (lot C)**, sauf l'aperçu de la formule rédigée :
  `QuantityCalculator` (Swift et Kotlin), un modèle de dimensions (octets,
  secondes, images) pour les tailles, débits, durées, images, fps et le timecode
  non-drop, plus la TVA et les dates ; mêmes cas dans `docs/vectors/math-units.json`,
  phrases de la barre dans `command-bar-v1.json`. Les nombres belges
  (« 1 250,50 € ») étaient déjà lus par les notes ; la barre les reconnaît aussi.
- Revue du lot C (même jour), décisions de Paul : l'écriture des résultats suit la
  langue du système (virgule et espace fine U+202F en français, point sans
  séparateur en anglais) ; un résultat déjà écrit dans l'autre écriture, de même
  valeur et même unité, n'est jamais réécrit (pas de va-et-vient entre appareils).
  Une ligne de TVA sans taux se calcule à 21 % partout ; le réglage est le taux que
  ⌘K écrit dans la ligne (« (6 %) »). TVA au cent, demi vers le haut ; durées sans
  jours si la ligne n'en a pas ; mots d'appel retirés dans ⌘K ; plages horaires
  hors des calculs.

**4. Grammaire de commandes et ligne de plan**
- Deux analyseurs, les mêmes en Swift et en Kotlin : un pour les commandes (rappel,
  ajout à une liste, minuteur et alarme, commandes de note, recherche, calcul, « pas
  dans AlphaNote ») et un pour les dates et heures en français et en anglais.
- Un fichier d'exemples commun, `docs/vectors/command-bar-v1.json`, rempli dans cet
  ordre :
  1. les formes que la barre enseigne déjà : « minuteur 25 min », « courses : pain,
     lait », « 12 km to mi », « 3 × 12 € » ;
  2. les jeux synthétiques ;
  3. tes vraies phrases (décision 13).
- La ligne de plan remplace la pastille « MODE ? ».
- L'ancien routage reste disponible derrière un réglage pendant une version, pour
  revenir en arrière à peu de frais.
- Les nombres belges (« 1 250,50 € ») doivent être compris.

**5. Rappels en langage courant**
- « rappelle-moi demain à 9h d'appeler Marc » → rappel demain 09:00, et la notification
  dit « appeler Marc ».
- « dans 20 minutes sortir le linge » → rappel à l'heure dite.
- « réunion avec le client demain à 18h » est noté, avec la suggestion « + Rappel
  18:00 ».
- Pour rester compatible, tes mots vont sur une ligne de texte au-dessus de la ligne
  `rappel …` : après les deux-points, cette ligne contient les types d'alerte.
- Aujourd'hui, le titre de la notification n'est pas le même sur Apple et sur Android :
  à aligner.

**6. Ajouter à une liste, commandes de note**
- « ajoute du lait et des œufs aux courses » ajoute à la liste Courses depuis n'importe
  quelle note. La cible est affichée, créée au besoin, et la note ouverte n'est jamais
  convertie.
- « épingle », « archive cette note », « nouvelle note », « passe la note en math »,
  « note vocale », « range mes notes » font ce qu'ils disent.
- Une suppression passe toujours par la confirmation existante.

**7. Une recherche qui trouve**
- La recherche ignore accents et majuscules, cherche tous les mots, accepte un début de
  mot et met les titres en premier.
- Les chiffres et les codes courts (« A4 », « 2K », numéros de facture) restent
  cherchables.
- La tolérance aux fautes de frappe vient plus tard.
- La table `note_embedding` disparaît, par une nouvelle migration.

**8. Suggestions des modèles**
- Un classifieur local réentraîné, avec une classe « à noter ». Il faut d'abord corriger
  ses données d'entraînement, où « rappelle-moi » est étiqueté minuteur.
- Un schéma JEV qui renvoie seulement une intention prise dans une liste fermée.
- En option, le modèle Apple sur l'appareil, lui aussi limité à cette liste.
- Un réglage « Suggestions ». Rien n'est envoyé sur le réseau pendant la frappe.

**9. Transparence**
- Un « Journal IA » en mémoire : ce qui est parti, vers où, quel moteur, quel délai,
  quel résultat.
- « Évaluer le serveur » rejoue un jeu de demandes synthétiques fourni avec l'app.
- Les sections 5.9, 6.4 et 10 de l'aide, GOALS.md et les textes des réglages sont
  réécrits selon l'ordre réel des moteurs.
- Un seul tableau « ce qui sort, vers qui, quand, activé par défaut ou non » sert de
  source à l'aide, aux réglages et aux tests.

**Plus tard, hors IA ou à décider :**
- Capturer de partout : le raccourci global ouvre la barre, une action iOS (App Intent,
  Raccourcis), une tuile Android dans les réglages rapides.
- Des suggestions sous la transcription d'une note vocale (« + piles AA → Courses »,
  « Rappel lun. 09:00 »).
- Le texte reconnu dans une image collée (décision 10).

---

## 5. Ce qui disparaît

| Aujourd'hui | Demain |
|---|---|
| « Aucun mode appliqué » : le texte est jeté | Le texte est noté tel quel, avec aperçu et annulation |
| Une liste remplace ou convertit la note ouverte | Les éléments s'ajoutent à la liste visée |
| « math: Calcul » en tête et changement de mode | Une ligne ajoutée ; un mode ne change que sur commande explicite |
| « code » change seulement l'étiquette de la note | Le texte est noté ; « passe la note en code » est une commande |
| « à 9h » devient un minuteur sans les mots | Un rappel ou une alarme qui garde tes mots |
| La barre demande l'un des cinq modes | La grammaire décide, les modèles suggèrent |
| La pastille « MODE ? » (mots-clés seulement) | La ligne de plan, tirée du code qui agit |
| La recherche « sémantique » sur 64 cases | La recherche lexicale de l'étape 7 |
| Le champ bloqué, effacé et refermé à l'envoi | Un champ jamais bloqué ; Échap garde le brouillon ; « Annuler » 10 s |

---

## 6. Écarté par les juges, et pourquoi

- **Faire courir JEV et le modèle local en parallèle, la première réponse valable
  gagnant.** Le plus rapide gagne toujours : on recrée le bug « Apple d'abord ».
- **Décider sur la probabilité renvoyée par JEV.** Elle vaut 1,000 sur des réponses
  fausses.
- **Laisser un modèle renvoyer des positions de mots ou des heures.** Les positions
  n'étaient exactes que 4 fois sur 8, et JEV ne peut pas renvoyer de texte.
- **Un catalogue de modèles de formules, ou deux moteurs qui doivent s'accorder.** Rien
  ne prouve que ce soit mieux, et le catalogue remplacerait la rédaction libre que tu as
  choisie le 24 octobre.
- **Traduction, résumé, réécriture, mots de recherche proposés par un modèle, « notes
  proches » par plongements, tri des lignes par JEV.** Ces fonctions sortent du contrat,
  ou leur bruit a été mesuré.
- **Retarder la synchro jusqu'à la fin du délai d'annulation, ou garder l'annulation sur
  disque.** Le premier est fragile ; le second laisse du texte de note en clair.
- **Ranger une note sur une étagère sans changer sa date de modification.** Avec la règle
  de synchro « la date la plus récente gagne », la note ne serait jamais envoyée.

---

## 7. Décisions à prendre

1. **La règle.** Le code décide ce que fait Entrée ; les modèles ne font que suggérer.
   D'accord ?
2. **Qui a le droit de classer.** Aujourd'hui, seul JEV classe. Le modèle Apple sur
   l'appareil et le classifieur local peuvent-ils proposer une suggestion ?
3. **L'ordre des moteurs de formules par défaut.**
   - Apple d'abord : hors ligne, tout reste sur le Mac, mais une réponse fausse comme
     60*60*7 l'emporte.
   - JEV d'abord quand il est joignable : plus juste (16/16), mais la phrase part vers
     ton serveur, et passe par Cloudflare si tu utilises l'adresse publique.
   - La réparation a ajouté le réglage « Rédiger d'abord avec » et garde Apple d'abord
     par défaut. Changer ce défaut tient en une ligne.
4. **Où va un texte non reconnu ?** Dans la note ouverte (avec la ligne de plan et
   « Annuler »), dans une note « Boîte de réception », ou faut-il demander ? Et que faire
   quand la note ouverte est un minuteur, une recette, une liste ou une note du coffre
   déverrouillée ?
5. **Un texte non reconnu part-il encore vers JEV pour une suggestion ?** Proposition :
   moteurs sur l'appareil seulement par défaut, et un réglage explicite pour JEV.
6. **La dictée.** Sur téléphone, la demande part quand tu t'arrêtes de parler, et c'est
   voulu. Seuls la fermeture et Échap cessent d'envoyer. On garde ainsi l'envoi
   automatique en fin de parole ?
7. **Les mots d'un rappel sur l'écran verrouillé et dans l'historique des
   notifications.** Permis, ou derrière un réglage ?
8. **Les heures par défaut.**
   - Un jour sans heure : 9 h ?
   - « matin » et « soir » : quelles heures ?
   - « lundi » dit un lundi : aujourd'hui ou dans une semaine ?
   - Le type de rappel par défaut : notification seule, ou avec sonnerie et vibration ?
9. **Étagères et synchro.** Ranger une note change sa date de modification, donc chaque
   note rangée est renvoyée au serveur. On garde ce fonctionnement, ou on range les
   étagères hors du contenu (changement de format) ?
10. **Texte reconnu dans une image collée.** Est-il acceptable dans une note, comme une
    transcription vocale ? Sur Android, cela demande ML Kit, première dépendance Google
    de l'app ; sinon, la fonction reste Apple seulement.
11. **Traduire, résumer, réécrire restent exclus ?** La barre répondrait « pas dans
    AlphaNote » et garderait le texte.
12. **La TVA par défaut pour « HT en TTC » : 21 % ?**
13. **Mesurer sur tes vraies phrases.** Un journal local, à activer toi-même et
    effaçable, jamais synchronisé, de tes demandes ⌘K pendant 2 à 3 semaines. Ou une
    trentaine de phrases réelles que tu donnes. Sans cela, tous les chiffres restent
    synthétiques.
14. **Les rappels et alarmes qui se répètent.** Aujourd'hui refusés avec un message.
    Les gérer (« tous les jours à 7h », « chaque lundi ») demande un format de rappel
    répété, lu par les trois plateformes.
15. **Un lien seul dans la barre : la règle avant JEV ?** Aujourd'hui JEV répond d'abord,
    et la règle des mots-clés ne sert qu'après lui.

### Réponses de Paul (21 décembre 2026)

1. La règle : **oui**, le code décide ce que fait Entrée.
2. Le modèle Apple et le classifieur local peuvent **suggérer**.
3. Formules : **Apple d'abord** par défaut, réglage « Rédiger d'abord avec » gardé.
4. Un texte non reconnu va dans une note **« Boîte de réception »**.
5. Un texte non reconnu ne part vers JEV que si un **réglage explicite** le permet.
6. Dictée : **on garde** l'envoi en fin de parole.
7. Les mots d'un rappel sur l'écran verrouillé : **derrière un réglage**.
8. Jour sans heure, « matin », « soir », « lundi » : **l'app demande**. Type de rappel
   par défaut : **sonnerie, vibration et notification**.
9. Étagères : **on les range hors du contenu** (changement de format).
    — fait le 22 décembre 2026 (lot E, docs/ETAGERES-HORS-CONTENU.md, réponses
    recommandées de Paul) : l'étagère est un champ à part, `shelf` et
    `shelfUpdatedAt` (Mac et iPhone : migration GRDB `v4_shelf` ; Android : les
    colonnes inutilisées `aiSummary` et `aiLastProcessedAt`, base toujours en
    version 1). Ranger ne touche ni le texte, ni `updatedAt`, ni l'appareil :
    plus de conflit, la note ne repart que pour son étagère. Sur le fil (Nextcloud,
    Wi-Fi v2, export JSON) : clés `shelf` et `shelfUpdatedAt` toujours écrites ;
    clés absentes = copie 0.7.0, sans avis. Migration une fois par appareil avant
    la première synchro : la ligne `thème : …` devient l'étagère, texte + 1 ms,
    envoyé une fois par le premier appareil. Taper `thème : X` reste un raccourci,
    absorbé en quittant la note ; export Markdown : dernière ligne `thème : X`,
    relue à l'import. Coffre : jamais d'étagère (changé le 26 décembre 2026 : comme les autres). Aide : ne jamais lancer
    « Ranger avec JEV » sur une 0.7.0. Cas partagés : docs/vectors/shelves-v1.json.
10. Texte reconnu dans une image collée : **d'accord**, ML Kit compris sur Android.
    — fait le 22 décembre 2026 (lot F) : à l'entrée d'une image (Mac : coller,
    glisser, Notes › Ajouter une image…, nouveau — le Mac ne montrait aucune image
    jusque-là, il a maintenant ses vignettes ; iPhone : sélecteur et Coller ;
    Android : sélecteur), son texte est reconnu sur l'appareil (Vision, précis,
    fr-FR et en-US ; ML Kit `text-recognition` 16.0.1, modèle latin embarqué) en
    arrière-plan, puis écrit comme une transcription vocale, en fin de texte
    au-dessus des pièces jointes : « Texte de l'image : » puis chaque ligne
    précédée de « > » (nettoyée : aucune ne peut devenir en-tête, rappel, thème,
    réglage de minuteur ou pièce jointe). Rien sans lettre ni chiffre ; jeté si
    l'image n'est plus là ; jamais dans le coffre ni dans une note minuteur ;
    « Retirer le texte » dans le message. Après la revue : imports en file hors
    du fil principal (10 images, 50 Mo au plus), transcriptions vocales
    nettoyées de même sans « > » — une ligne qui piloterait la note reçoit
    « — » devant (docs/vectors/voice-transcripts.json, décision de Paul :
    « nettoyer seulement ») ; APK de release : arm64-v8a et armeabi-v7a
    seulement (décision de Paul).
    Réglage « Reconnaître le texte des images » (oui par défaut). Cas partagés :
    docs/vectors/image-text.json. Android : les statistiques d'usage d'ML Kit
    (datatransport, CCT) sont coupées en retirant l'inscription du backend du
    manifeste ; l'APK de debug passe de 41,5 à 89,3 Mo (bibliothèque OCR native,
    une par ABI) ; la release ne garde que les deux ABI ARM.
11. Traduire, résumer, réécrire : **à intégrer**, avec le même ordre de moteurs que
    les formules (Apple d'abord, JEV ensuite si activé ; Android par JEV). Les notes du
    coffre ne vont jamais vers JEV.
    — fait le 22 décembre 2026 (lot D) : règles ⌘K « traduis en … », « résume »,
    « résumé en N points », « réécris plus court / plus formel / plus simple »,
    « corrige les fautes » (`CommandRule.writing`, cas partagés dans
    command-bar-v1.json), aperçu avant toute écriture (Remplacer la note, Insérer en
    dessous, Copier, Annuler), écriture annulable, consignes fixes montrées dans
    Réglages › IA, 8 000 caractères au plus. Sur la note entière seulement (pas de
    sélection). Après la revue : pas de secours silencieux vers JEV — si Apple
    Intelligence échoue, l'aperçu propose « Envoyer au serveur JEV » et rien ne part
    sans ce choix (sauf « Rédiger d'abord avec : Serveur JEV ») ; le texte affiché est
    exactement celui écrit ; cas partagés dans docs/vectors/writing-v1.json.
12. TVA : **21 % par défaut**, modifiable dans un réglage — fait le 21 décembre 2026
    (lot C : Réglages › Général sur Mac, › Notes sur iPhone et Android). Après la
    revue : une ligne sans taux est toujours à 21 % ; le réglage est le taux que ⌘K
    écrit dans une nouvelle ligne (« 100 HT en TTC (6 %) »).
13. Journal local de mesure : **d'accord**.
    — fait le 22 décembre 2026 (lot F) : réglage « Journal des demandes ⌘K
    (local) », coupé par défaut ; fichier privé command-journal.json (Mac et
    iPhone : Application Support/AlphaNote, exclu des sauvegardes ; Android :
    noBackupFilesDir), jamais dans la base, jamais synchronisé ni envoyé, jamais
    une demande du coffre. Par entrée : heure UTC, phrase, issue (rule, inbox,
    asks, writing, cancelled), règle, note écrite ou non, suggestion et sa
    source, puis les choix « appliquer » / « annuler ». 5 000 entrées au plus,
    coupé tout seul après 21 jours (une ligne le dit), Exporter… (JSON),
    Effacer le journal, nombre d'entrées. Forme commune :
    docs/vectors/command-journal-v1.json.
14. Rappels et alarmes qui se répètent : **à gérer** — fait le 21 décembre 2026, format A
    et vraie alarme répétée (docs/RAPPELS-REPETES.md, « Décisions de Paul »).
15. Un lien seul : **la règle d'abord**, sans appeler JEV.

---

## 8. Garde-fous à poser quelle que soit la suite

- **Android : la base Room est ouverte avec `fallbackToDestructiveMigration`**
  (version 1). Le moindre changement de schéma effacerait toutes les notes à la mise à
  jour. Il faut une vraie migration avant tout changement de schéma, à commencer par la
  suppression de `note_embedding`. En attendant, les lots de réparation ont pour règle de
  ne pas toucher au schéma.
- **La CI ne lance que `swift build` et `swift test`.** Sans tests Kotlin en CI, les
  fichiers d'exemples communs ne protègent pas l'égalité entre plateformes.
- **Le http vers JEV.**
  - Android le limitait au réseau local.
  - Sur Mac et iOS, rien n'empêchait d'envoyer le jeton d'accès Cloudflare en http vers
    une adresse publique ; iOS autorise tout le http au niveau du système.
  - Fait : la même règle vaut maintenant sur les trois plateformes (section 3).
- **Le modèle Apple « Private Cloud Compute ».** Fait : un test vérifie que le code ne le
  référence jamais, car il enverrait le texte chez Apple.
- **Ce que reçoit le faux serveur JEV des tests.** Fait : pour chaque fonction, les tests
  vérifient la requête exacte, et qu'aucune note du coffre, aucun brouillon non envoyé
  ni aucun texte hors des champs prévus n'y parvient.
- **Le texte venu de l'extérieur** (image, transcription, recette) est nettoyé avant
  d'être écrit. Une ligne `rappel …` arme une notification, une ligne math se calcule et
  un en-tête change le mode : un tel texte ne doit pas créer ces lignes par accident.
