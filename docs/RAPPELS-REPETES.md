# Rappels et alarmes qui se répètent

Décision 14 du 21 décembre 2026 : « à gérer ». Ce document proposait le format ; Paul a
répondu le jour même (section « Décisions de Paul, 21 décembre 2026 » à la fin), et
c'est codé sur Mac, iPhone et Android (section « Ce qui est fait »). Les sections 1 à 9
gardent la proposition telle qu'elle a été validée ; la §7 est remplacée par la vraie
alarme répétée.

## 1. Ce que lisent les versions actuelles (0.7.0)

Une ligne de rappel est lue par la même expression sur les trois plateformes :

    ^\s*rappel\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s*:\s*(.+?)\s*$

- Mac et iPhone : `Sources/AlphaNote/Reminders/Reminders.swift:29-31` ; Android :
  `domain/Reminders.kt:34`.
- Après les deux-points, le texte est coupé aux virgules ; chaque morceau est nettoyé
  (espaces, minuscules) et gardé seulement s'il vaut `notification`, `sonnerie` ou
  `vibration` (`Reminders.swift:55`, `Reminders.kt:44` avec `ReminderKind.fromRaw`). Un
  morceau inconnu est jeté sans erreur. La ligne n'est ignorée que si aucun morceau
  n'est connu (`Reminders.swift:56`).
- Cas déjà fixé dans `docs/vectors/reminder-lines.json` :
  `rappel 2026-11-10 18:00 : notification, bip` → lu, natures `notification`.
- Les autres lecteurs (éditeur, listes, thèmes, tri, minuteur) n'utilisent que
  `isReminderLine` (même expression) ou `parse` : aucun ne plante sur un texte inconnu.
  Le tri (`NoteOrganizer.swift:126`, `NoteOrganizer.kt:100`) protège une note dont un
  rappel est à venir.

## 2. Trois formats comparés

**A. Un morceau de plus, après les natures (recommandé)**

    rappel 2026-12-22 07:00 : notification, sonnerie, vibration, chaque jour

- 0.7.0 : la ligne est lue. « chaque jour » est un morceau inconnu, jeté. Le rappel du
  22 décembre à 07:00 sonne **une fois**, avec ses trois natures, puis plus jamais.
- Défaut : sur un vieil appareil, la répétition est perdue en silence après la première
  fois. La première fois, au moins, sonne juste.

**B. La répétition collée aux natures par un autre signe (à éviter)**

    rappel 2026-12-22 07:00 : notification, sonnerie ; chaque jour

- 0.7.0 : le morceau « sonnerie ; chaque jour » n'est pas une nature, il est jeté avec
  la sonnerie. Le rappel sonne une fois, **en silence** (notification seule). Piège.

**C. Une ligne qui ne ressemble pas à un rappel**

    rappel chaque jour 07:00 : notification, sonnerie

- 0.7.0 : l'expression exige une date juste après « rappel » : la ligne est du texte
  ordinaire. Aucun rappel du tout sur un vieil appareil ; la ligne s'affiche comme une
  phrase.
- Plus propre pour le format, mais un appareil pas encore mis à jour ne sonne jamais.

Recommandation : **A**. Les trois plateformes sortent ensemble ; le cas d'un vieil
appareil ne dure que le temps d'une mise à jour, et il sonne au moins la première fois.

## 3. Le format A en détail

    rappel <AAAA-MM-JJ HH:MM> : <natures>, <répétition>[, jusqu'au <AAAA-MM-JJ>]

- La date et l'heure : **la première occurrence** (l'ancre). Elle ne change jamais :
  l'app ne réécrit pas la ligne à chaque sonnerie (sinon chaque note renverrait une
  modification à la synchro).
- Les natures : comme aujourd'hui, toujours avant la répétition.
- La répétition : un seul morceau, **sans virgule** (sinon il serait coupé en deux).

Répétitions reconnues :

| Morceau | Sens |
|---|---|
| `chaque jour` | tous les jours à l'heure de l'ancre |
| `tous les 2 jours` | un jour sur deux, à partir de l'ancre |
| `chaque semaine` | le jour de semaine de l'ancre |
| `chaque lundi et jeudi` | ces jours-là (`et` entre les jours, pas de virgule) |
| `chaque mois` | le jour du mois de l'ancre |
| `chaque année` | le jour et le mois de l'ancre |
| `toutes les 2 heures` | toutes les N heures depuis l'ancre |
| `toutes les 30 minutes` | toutes les N minutes depuis l'ancre (15 au minimum) |

- `jusqu'au 2027-03-31` : facultatif ; dernière occurrence ce jour-là au plus tard.
  0.7.0 le jette aussi (morceau inconnu).
- Majuscules et espaces ignorés, comme pour les natures. Un morceau inconnu reste jeté,
  comme aujourd'hui : un futur format ne casse pas 0.8.

Exemples dans une note (les mots au-dessus, comme le lot B) :

    Prendre les médicaments
    rappel 2026-12-22 08:00 : notification, sonnerie, vibration, chaque jour

    Sortir les poubelles
    rappel 2026-12-22 20:00 : notification, sonnerie, vibration, chaque lundi et jeudi

    Payer le loyer
    rappel 2027-01-01 09:00 : notification, sonnerie, vibration, chaque mois

    Boire de l'eau
    rappel 2026-12-21 10:00 : notification, toutes les 2 heures, jusqu'au 2026-12-21

## 4. Calcul de la prochaine occurrence

- Toujours en **heure locale du moment** (comme les rappels simples) : « 08:00 chaque
  jour » sonne à 08:00 à Bruxelles comme à Montréal.
- Jour, semaine, mois, année : on avance la date, on garde l'heure de l'ancre.
- Passage à l'heure d'été et d'hiver : mêmes règles que `reminder-lines.json`. Heure
  sautée (02:30) : décalée d'autant (03:30), **ce jour-là seulement**, le lendemain
  revient à 02:30. Heure vécue deux fois : la première.
- Fin de mois : `chaque mois` ancré un 31 sonne **le dernier jour** des mois plus courts
  (30 avril, 28 ou 29 février), puis revient au 31. Pareil pour le 29 février en
  `chaque année` (28 février). Proposition : ne jamais sauter un mois ; un loyer ne se
  saute pas.
- `toutes les N heures/minutes` : en **temps écoulé** depuis l'ancre (une durée vraie,
  le passage à l'heure d'été n'ajoute ni ne retire d'occurrence).
- Une ancre qui n'existe pas (30 février) rend la ligne illisible, comme aujourd'hui.

## 5. Programmation par plateforme

**Mac.** Chaque occurrence est une notification simple (`repeats: false`), comme
aujourd'hui, identifiant `uuid|AAAA-MM-JJ HH:MM` de l'occurrence. On programme les
occurrences des 30 prochains jours (au plus 50 par ligne), refaites à chaque passage
(lancement, synchro, sauvegarde, retour dans l'app).

**iPhone.** Même chose, mais dans la limite actuelle : 50 demandes en attente au total
pour les rappels (`ReminderScheduler.platformLimit`), choisies parmi les plus proches
(`nearest`). Les occurrences d'un rappel répété entrent dans ce tri comme des rappels
ordinaires ; « toutes les 30 minutes » ne mange donc pas toute la place, elle prend ses
prochaines heures et les autres rappels restent dedans. Les suivantes prennent leur
place au prochain passage (déjà le fonctionnement de `nextTopUp`).

Pourquoi pas `UNCalendarNotificationTrigger(repeats: true)` : il ne sait faire que « même
heure chaque jour / chaque lundi / chaque mois le N ». Il ne sait pas « tous les 2
jours », « le dernier jour du mois » ni « jusqu'au », et ses demandes ne se distinguent
plus par occurrence (annulation, rappel manqué). Un seul mécanisme pour tous les cas.

**Android.** Une seule alarme exacte (`setAlarmClock`, ou approchée si l'autorisation
est retirée, comme aujourd'hui) pour **la prochaine occurrence**. Quand elle sonne, le
récepteur affiche la notification puis arme la suivante. Elle est aussi recalculée au
démarrage, au lancement, après une synchro et au changement de fuseau (les points où
`rescheduleAll` tourne déjà). Le code d'alarme reste `uuid|occurrence` haché.

## 6. Rappel manqué

- Aujourd'hui (Android) : un rappel suivi dont l'heure est passée sans sonner (téléphone
  éteint, arrêt forcé) est dit une fois (`takeMissed`).
- Pour un rappel répété : on dit **seulement la dernière occurrence manquée**, une fois
  (« Rappel de 08:00 manqué — le téléphone était éteint »), pas les dix d'une semaine
  éteinte. Puis on arme la suivante.
- Mac et iPhone : comme aujourd'hui, le système délivre ce qu'il a programmé ; rien de
  plus.

## 7. Alarmes qui se répètent

*Proposition d'origine, non retenue (Paul veut une vraie alarme répétée, voir la fin) :*

Une alarme de note minuteur (`alarm 07:00`) est armée sur l'appareil, pas dans le texte :
la répéter demanderait un état synchronisé qu'elle n'a pas. Proposition : « réveille-moi
tous les jours à 7h » devient un **rappel répété avec sonnerie et vibration**, dans une
note à lui. Sur Android, sa sonnerie passe déjà par le canal alarme (`USAGE_ALARM`). Pas
de nouvelle ligne pour les minuteurs. (0.7.0 lirait d'ailleurs `alarm 07:00 chaque jour`
comme `alarm 07:00` : la première heure trouvée, le reste ignoré.)

## 8. La barre

Le refus actuel reste tant que tu n'as pas validé. Ensuite :

| Phrase | Ligne écrite (demandée le dimanche 20 décembre à 08:00) |
|---|---|
| « rappelle-moi tous les jours à 7h de prendre mes médicaments » | `rappel 2026-12-21 07:00 : …, chaque jour` |
| « chaque lundi à 9h : réunion » | `rappel 2026-12-21 09:00 : …, chaque lundi` |
| « rappelle-moi toutes les 2 heures de boire de l'eau » | ancre = maintenant + 2 h, `toutes les 2 heures` (l'app demande jusqu'à quand ?) |
| « le 1er de chaque mois à 9h : loyer » | `rappel 2027-01-01 09:00 : …, chaque mois` |
| « chaque 24 décembre à 9h : anniversaire de Léa » | `rappel 2026-12-24 09:00 : …, chaque année` |

- Sans heure (« tous les jours : médicaments ») : l'app demande, comme le lot B.
- « chaque lundi » dit un lundi avant l'heure : la première fois est aujourd'hui (une
  répétition n'a pas l'ambiguïté d'un seul lundi).
- Une répétition qui appartient à la tâche (« planning de chaque semaine ») reste du
  texte, comme aujourd'hui.

## 9. Exemples partagés à ajouter

- `docs/vectors/reminder-lines.json` : la ligne de chaque répétition, avec sa première
  occurrence et `repeat` ; `notification, bip, chaque jour` (inconnu jeté) ; ancre
  impossible (`2027-02-30`).
- `docs/vectors/reminder-repeats.json` (nouveau) : ligne, `now`, `zone`, les 5
  prochaines occurrences attendues. Par exemple :
  - `chaque jour` à 02:30 autour du 28 mars 2027 → …27 mars 02:30, 28 mars 03:30, 29 mars
    02:30 ;
  - `chaque mois` ancré le 2027-01-31 → 31 janv., 28 févr., 31 mars, 30 avr., 31 mai ;
  - `chaque année` ancré le 2028-02-29 → 2029-02-28 ;
  - `toutes les 2 heures` à travers le passage à l'heure d'hiver (heures écoulées) ;
  - `jusqu'au` : rien après la date de fin ;
  - `chaque lundi et jeudi` depuis un mercredi.
- `docs/vectors/reminder-requests.json` : les phrases du tableau §8 passent de
  `unreadable` à une ligne attendue.
- `docs/vectors/reminder-missed.json` (nouveau, Android) : une semaine éteinte → une seule
  occurrence dite.

## Questions pour Paul

1. Format A (le vieil appareil sonne une fois puis se tait) ou C (il ne sonne jamais) ?
2. `chaque mois` ancré un 31 : le dernier jour des mois courts (proposé), ou sauter ?
3. Un minimum pour `toutes les N minutes` : 15 minutes te va ?
4. « réveille-moi tous les jours à 7h » en rappel répété avec sonnerie (proposé), ou
   faut-il une vraie alarme répétée dans la note minuteur ?
5. Faut-il pouvoir arrêter une répétition depuis la notification (« Arrêter ») en plus
   d'effacer la ligne ?

## Décisions de Paul, 21 décembre 2026

1. **Format A.** Un appareil en 0.7.0 sonne une fois, à l'ancre, puis se tait (la
   répétition est un morceau inconnu, jeté : `Reminders.swift`, `Reminders.kt`).
2. **`chaque mois` ancré un 31** : le dernier jour des mois plus courts, puis de nouveau
   le 31 ; 29 février en `chaque année` → 28 février les années ordinaires.
3. **15 minutes au minimum** pour `toutes les N minutes`.
4. **« réveille-moi tous les jours à 7h » : une vraie alarme répétée**, dans une note
   minuteur, qui se réarme seule chaque jour. Les autres répétitions sont des rappels.
5. **Un bouton « Arrêter »** sur la notification d'un rappel répété : il retire la
   répétition de la note, donc l'arrêt se synchronise sur tous les appareils.

## Ce qui est fait

### Ligne de rappel

Comme §3. Règles fixées en codant :

- La première répétition lisible de la ligne compte ; une date de fin sans répétition
  est ignorée. Une répétition illisible (`toutes les 10 minutes`, `; chaque jour`) est
  jetée comme une nature inconnue : la ligne reste un rappel simple.
- L'ancre sonne toujours (c'est ce que fait 0.7.0) ; `chaque lundi et jeudi` ancré un
  mardi sonne donc ce mardi-là, puis les lundis et jeudis.
- `jusqu'au` s'applique aussi à l'ancre : rien après ce jour-là (jour local de
  l'occurrence).
- Forme écrite par l'app (toujours la même) : `chaque jour`, `tous les N jours`,
  `chaque semaine`, `chaque lundi et jeudi` (jours dans l'ordre de la semaine),
  `chaque mois`, `chaque année`, `toutes les heures`, `toutes les N heures`,
  `toutes les N minutes`, puis `jusqu'au AAAA-MM-JJ`. Lus aussi : `tous les jours`,
  `toutes les semaines`, `tous les mois`, `tous les ans`, `chaque annee`, majuscules et
  espaces multiples, apostrophe courbe.
- Code : `Sources/AlphaNote/Reminders/ReminderRepeat.swift`, `Reminders.swift` ;
  Android `domain/ReminderRepeat.kt`, `domain/Reminders.kt`.

### Programmation

- **Mac et iPhone** : une notification par occurrence (identifiant
  `uuid|AAAA-MM-JJ HH:MM` de l'occurrence ; la seconde d'une heure vécue deux fois porte
  en plus son décalage, `… 02:30 +01:00`, et est programmée par le temps qui reste),
  celles des 30 prochains jours, 50 au plus par ligne. Une ligne dont la prochaine fois
  tombe au-delà des 30 jours (rappel annuel, `tous les 45 jours`) programme quand même
  cette prochaine fois.
- **iPhone, 50 places** : les rappels simples d'abord, tous (ou les 50 plus proches) ; un
  rappel répété fréquent ne les chasse jamais. Les places restantes vont d'abord par
  10 au plus à chaque ligne répétée, puis aux occurrences les plus proches. Une note
  modifiée repasse par la même répartition. Les minuteurs et alarmes ont les 14 autres
  places (64 au total) : les sonneries d'avance d'une alarme répétée (6 au plus) se
  partagent ce qui reste après une place par minuteur armé.
- Une nouvelle passe est due dès que la première occurrence programmée d'un rappel
  répété est passée : au retour dans l'app, à la synchro, et sur le Mac aussi à
  l'activation de l'app et à l'heure due (minuterie).
- Calcul toujours dans le calendrier grégorien, dans le fuseau du moment, quel que soit
  le calendrier du système (bouddhiste, japonais).
- Une heure dite qui n'existe pas (02:30 la nuit du passage à l'heure d'été) s'écrit
  telle que dite, `02:30`, comme Android : la ligne sonne à 03:30 ce jour-là et à 02:30
  les autres jours.
- **Note archivée** (décision de Paul) : ses rappels répétés et son alarme répétée ne
  sonnent plus ; désarchivée, ils reprennent. Les rappels simples d'une note archivée
  gardent le comportement d'avant.
- **Android** : une seule alarme exacte, pour la prochaine occurrence ; réarmée quand
  elle sonne, au démarrage, au lancement, après une synchro et au changement de fuseau.
- **Manqué** (Android) : seulement la dernière occurrence passée depuis celle qui était
  armée, dite une fois, puis la suivante est armée (`docs/vectors/reminder-missed.json`).

### Bouton « Arrêter »

Sur la notification d'un rappel répété (Mac, iPhone, Android). Il retire de la première
ligne répétée de cette ancre la répétition et la date de fin, rien d'autre (fin de ligne
gardée) (`Reminders.withoutRepeat`,
vecteurs `stops` de `reminder-repeats.json`). La note est enregistrée et se synchronise :
les autres appareils cessent aussi. Sur Android, le bouton lance aussitôt une passe de synchro serveur (8 s au plus, dans la fenêtre du récepteur) ; la synchro Wi-Fi locale attend la prochaine ouverture de l'app. Note introuvable (supprimée, au coffre) : rien n'est écrit, c'est dit. La ligne restante est un rappel simple dont l'ancre
est passée : il ne sonne plus. Une note du coffre n'a jamais de rappel.

### Alarme répétée (note minuteur)

    timer: Réveil
    alarm 07:00
    répéter : chaque jour

    alarm 06:30
    répéter : chaque lundi et jeudi

- La répétition est **sur sa propre ligne**, sous la ligne de réglage : `répéter :`
  (majuscules et accents libres), puis `chaque jour` ou des jours de la semaine. Une
  version 0.7.0 qui adopte une heure synchronisée réécrit la ligne `alarm HH:MM` : sur sa
  propre ligne, la répétition n'est pas touchée (revue du 21 décembre 2026 ; la première
  forme, `alarm 07:00 chaque jour`, la perdait). Cette première forme est encore lue.
- Seuls `chaque jour` et des jours de la semaine sont des alarmes répétées ;
  « réveille-moi le 1er de chaque mois à 7h » devient un rappel répété (avec sonnerie).
- Les versions récentes **arment l'alarme d'après le texte**, sur chaque appareil, au
  lancement et après chaque synchro. Quand elle sonne, la session se réarme aussitôt
  pour l'occurrence suivante (cherchée 30 s après la sonnerie : jamais la même deux
  fois) ; couper le son ne la désarme pas. La désarmer à la main (bouton, remise à zéro)
  la laisse désarmée sur cet appareil tant que sa ligne ne change pas ; l'armer à la
  main d'une note qui dit `répéter` l'arme répétée.
- Arrêter partout : « Arrêter la répétition » sur la notification (iPhone, Android), ou
  effacer la ligne `répéter`. L'alarme armée par la répétition est alors désarmée sur
  chaque appareil à la synchro suivante.
- **0.7.0** (lu dans le code de `b25e8f1`) : `timerParameters` (Mac, iPhone) et
  `TimerRegistry.parameters` (Android) ne lisent que la ligne de réglage, la première
  dont le premier mot est un mode ; `répéter : chaque jour` n'en est pas une et est
  ignorée. 0.7.0 montre donc une alarme ordinaire à 07:00, pas armée d'elle-même ;
  armée à la main, elle sonne une fois. La ligne `répéter` reste dans le texte de la
  note (visible comme une ligne ordinaire) ; `contentWithTimerLine` ne remplace que la
  ligne de réglage, il ne l'efface pas. Rien ne plante.
- Une alarme manquée app fermée est dite une fois (la dernière occurrence), puis la
  suivante est armée.
- Code : `NoteStore.alarmRepeatDays`, `NoteStore.withoutAlarmRepeat`, `NoteStore.repeatingAlarmContent`,
  `TimerSession.secondsUntil(_:days:from:calendar:)`, `TimerSession.repeatDays` ;
  Android `TimerRegistry`, `TimerSession.kt`.

### La barre

Le refus est remplacé. Exemples (dimanche 20 décembre 2026, 08:00) :

| Phrase | Résultat |
|---|---|
| « rappel chaque lundi à 9h : sport » | `rappel 2026-12-21 09:00 : …, chaque lundi` |
| « rappel tous les lundis et jeudis à 20h : poubelles » | `…, chaque lundi et jeudi` |
| « rappelle-moi toutes les 2 heures de boire de l'eau » | `rappel 2026-12-20 10:00 : …, toutes les 2 heures` |
| « rappel toutes les 10 minutes : boire » | refusé : 15 minutes au moins |
| « rappelle-moi le 1er de chaque mois à 9h de payer le loyer » | `rappel 2027-01-01 09:00 : …, chaque mois` |
| « rappel chaque 24 décembre à 9h : anniversaire de Léa » | `…, chaque année` |
| « rappel chaque jour à 7h jusqu'au 31 décembre : vitamines » | `…, chaque jour, jusqu'au 2026-12-31` |
| « réveille-moi tous les jours à 7h » | note minuteur `alarm 07:00` + `répéter : chaque jour`, armée |
| « mets une alarme chaque lundi à 7h » | note minuteur `alarm 07:00` + `répéter : chaque lundi`, armée |
| « rappel tous les jours : médicaments » | l'app demande l'heure, la répétition est gardée |

Règles :

- Première occurrence : l'heure dite, le premier jour qui convient à partir
  d'aujourd'hui (aujourd'hui si l'heure n'est pas passée). « chaque lundi » dit un lundi
  avant l'heure : aujourd'hui, sans question. Un jour dit en plus (« demain à 8h … tous
  les jours ») donne le premier jour.
- `toutes les N heures/minutes` sans heure : maintenant + N, à la minute suivante.
- `le 1er de chaque mois`, `tous les 15 du mois` : ce jour-là chaque mois ; `à la fin de
  chaque mois` : le dernier jour du mois en cours (ancré un 30, il sonne ensuite le 30 ;
  limite connue du format, l'ancre ne dit pas « dernier jour »).
- `chaque 24 décembre`, `tous les 15/01` : chaque année ; `quotidien`, `hebdomadaire`,
  `mensuel`, `annuel`, `every day` : la répétition correspondante.
- `jusqu'au 31 décembre`, `jusqu'au 31/12[/2027]` : la date de fin (sans année : la
  prochaine) ; avant la première occurrence : refusé.
- Sans heure : l'app demande (heures proposées du lot B), et la répétition est gardée.
- Une répétition qui appartient à la tâche (« planning de chaque semaine ») reste du
  texte, comme avant.
- « Annuler » (lot A) retire la ligne ou la note créée, répétée ou non, et la désarme ;
  pour une alarme répétée, la note minuteur créée est retirée et son alarme désarmée.

Vecteurs : `reminder-lines.json` (`repeat`, `until`), `reminder-repeats.json`
(occurrences, `alarms`, `stops`), `reminder-missed.json`, `reminder-requests.json`
(`repeat`, `until`, `alarm`), `timer-notes.json` (alarme répétée lue comme avant).
