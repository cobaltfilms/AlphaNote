# Lot E — Les étagères hors du texte de la note (validé le 22 décembre 2026, fait)

> Depuis le 25 décembre 2026, l'interface ne dit plus que « rayon » : c'est
> l'étagère de ce document. Le regroupement « Par rayon » et la feuille
> « Thème… » sont remplacés par la barre des rayons (GOALS.md, `ShelfBar`).
> Le format et la synchro décrits ici ne changent pas.

Décision 9 de Paul (IA-REFONTE.md, 21 décembre 2026) : le thème quitte le texte.
Aujourd'hui c'est une ligne `thème : …` dans la note (NoteThemes.swift:5-9) : la ranger
change `updatedAt` et renvoie la note au serveur. Paul a validé ce document le
22 décembre 2026 avec chaque réponse recommandée (section 10) ; voir section 11.

Ce qui ne change pas : un thème choisi à la main et un thème posé par « Ranger avec JEV »
sont la même chose, la même ligne (NoteStore.swift:547-555 et 621-627). Le thème
**proposé** (ThemeSorter) n'est jamais enregistré. On garde ça : un seul champ, sans
origine, et le thème proposé reste calculé sur l'appareil.

## 1. Où ranger le thème, et comment il voyage

**Sur le fil** (JSON Nextcloud, Wi-Fi v2, export JSON) : deux clés en plus dans
`CloudNoteDTO`. `schemaVersion` reste à 1 : personne ne le lit.

```json
{ "uuid": "…", "content": "Tarte aux pommes\n200 g de farine",
  "updatedAt": "2026-12-20T18:02:11.457+00:00", "lastModifiedByDeviceId": "…",
  "shelf": "Cuisine", "shelfUpdatedAt": "2026-12-22T09:14:03.120+00:00", … }
```

- `shelf` : le nom normalisé (`NoteThemes.normalized`, 40 caractères au plus), ou `null`.
- `shelfUpdatedAt` : la date du dernier rangement, ou `null` (jamais rangée).
- Les nouvelles versions écrivent **toujours** les deux clés, `null` compris (côté Swift
  il faut un `encode` écrit à la main : le code généré omet les `nil`).
- **Clé absente = l'auteur est une 0.7.0**, qui ne sait rien du thème : on garde le thème
  d'ici. En mémoire : `shelf: ShelfState?`, où `nil` veut dire « inconnu ».

**Mac et iPhone (GRDB)** : migration ajoutée en fin de liste, `v4_shelf`, qui crée
`shelf TEXT` (nul) et `shelfUpdatedAt DATETIME` (nul). Une 0.7.0 ne lit et n'écrit que
ses colonnes (Note.swift:132-168) : après un retour en arrière, les deux colonnes restent
intactes. Je n'ai pas encore vérifié qu'une migration inconnue ne bloque pas GRDB.

**Android (Room) — je recommande de réutiliser deux colonnes, sans changer le schéma.**
`aiSummary` (TEXT NOT NULL, `""`) et `aiLastProcessedAt` (INTEGER, nul) existent depuis le
début et ne servent plus : rien ne les écrit, et la synchro les garde déjà telles quelles
(NoteRepository.kt:168-172).
Dans Note.kt : `@ColumnInfo(name = "aiSummary") val shelf: String = ""` (`""` = pas de thème)
et `@ColumnInfo(name = "aiLastProcessedAt") val shelfUpdatedAt: Long? = null`. Les noms
des colonnes ne changent pas, donc le hachage du schéma de Room non plus : la base reste
en version 1, et rien n'est effacé, ni à la mise à jour ni en revenant à la 0.7.0.

| Option Android | Risque |
|---|---|
| **A. Réutiliser les deux colonnes (recommandé)** | Des noms trompeurs dans le SQL. Un test doit vérifier que le hachage du schéma n'a pas bougé. |
| B. Une base ou un DataStore à part, indexé par uuid | Plus de transaction commune avec la fusion de la note, et un second endroit à exporter. |
| C. Room version 2, avec une `Migration` explicite et sans repli destructif | Une erreur de migration fait planter l'app au lancement. Revenir à la 0.7.0 (version 2 → 1) passe par `fallbackToDestructiveMigration()` (AppDatabase.kt:43) et **efface toutes les notes**. |

Il faudra sortir un jour de `fallbackToDestructiveMigration()`, mais dans un lot à part.

## 2. Migration des notes

À la première ouverture de la nouvelle version, une seule fois par appareil (repère
`shelvesMigratedV1` dans les préférences), avant la première synchro. Pour chaque note
active ou archivée, hors coffre, qui contient une ligne de thème :

1. `shelf = NoteThemes.explicit(in: content)`, et `shelfUpdatedAt = updatedAt` de la note ;
2. `content = NoteThemes.removingTheme(from: content)` (mêmes règles que
   theme-lines.json : « theme: dark » reste) ;
3. `updatedAt = updatedAt + 1 ms`. **`lastModifiedByDeviceId` ne change pas.**

Le résultat est **le même sur chaque appareil**. Le premier appareil mis à jour envoie
ces notes, une fois chacune. Les suivants lisent des copies identiques aux leurs et
n'envoient rien. Les notes sans ligne de thème ne bougent pas.

Les empreintes de synchro ne changent pas pour ces notes, car les deux champs n'y entrent
que si `shelfUpdatedAt` n'est pas nul. Sans cette précaution, toutes les notes
repartiraient (SyncEngine.swift:478-480, SyncEngine.kt:534).

Le « +1 ms » reprend `deleteIfStillBlank` (Note.swift:449). Une vraie modification faite
ailleurs après la date d'origine gagne toujours : la note revient avec sa ligne, qui est
absorbée de nouveau.

On rejoue cette même absorption quand une ligne de thème entre par la synchro (venue
d'une 0.7.0), par un import, ou par la frappe (voir Q4). La ligne remplace le thème
seulement si la version qui la porte est plus récente que `shelfUpdatedAt`. Les notes
supprimées ne sont pas touchées : elles le seront si on les restaure.

## 3. Ce que fait une 0.7.0 (code actuel)

- **Clés inconnues ignorées partout.** Mac et iPhone : `CloudNoteDTO` utilise le décodage
  Codable généré (SyncModels.swift:4-17), lu par NextcloudWebDAVClient.swift:195 et
  LANSync.swift:951. Android lit champ par champ avec `JSONObject` (SyncModels.kt:265-283).
- **Un changement de thème seul** change l'ETag du fichier. La 0.7.0 relit le fichier et
  trouve une note identique à la sienne, sans les clés de thème (Note.swift:414-417) : elle
  n'écrit rien et ne renvoie rien (SyncEngine.swift:562-563, SyncEngine.kt:451).
- **Une note dont la ligne a disparu** est plus récente d'1 ms. Elle gagne comme toute
  version plus récente (SyncEngine.swift:703-710, SyncModels.kt:307-319) : pas de conflit.
  La 0.7.0 n'enregistre le thème nulle part. Elle ne croit donc pas qu'on l'a retiré :
  elle affiche le thème proposé ou « Sans thème » (NoteThemes.swift:220-236).
- **Ses écritures** (texte modifié, nouvelle ligne de thème) partent sans les clés de
  thème. Ici, on garde le thème et on absorbe la ligne.
- **Le piège** : sur une 0.7.0, « Ranger avec JEV » prend pour candidates toutes les notes
  sans ligne (ThemeClassificationFeature.swift:54-58, ThemeClassification.kt:56-59). Il
  les renverrait à JEV et réécrirait des lignes, qui écraseraient les thèmes à
  l'absorption. Une 0.7.0 ne peut pas non plus retirer un thème.

## 4. Règle de fusion

- **Le texte et les autres champs** : règle actuelle inchangée (la date `updatedAt` la
  plus récente gagne, puis l'appareil, puis la suppression).
- **Le thème se fusionne à part.** Le `shelfUpdatedAt` le plus récent gagne. À égalité,
  une valeur l'emporte sur `null`, puis on prend la plus petite `NoteThemes.key`. Une copie
  sans les clés n'a pas d'avis. On adapte `takeSyncedFields` (Note.swift:462) et la copie
  de NoteRepository.kt:168.
- **Ranger une note** ne change que `shelf` et `shelfUpdatedAt` : ni `updatedAt`, ni
  `lastModifiedByDeviceId`.
- **Envoyer une note** (`shouldUploadLocal`) : quand son texte gagne, ou quand son thème
  est plus récent que celui de la copie. Si la copie n'a pas les clés : avec Nextcloud, on
  envoie une fois pour remettre le thème dans le fichier ; en Wi-Fi avec un Mac en 0.7.0,
  on n'envoie pas, sinon chaque passe de 2 minutes renverrait toutes les notes rangées.

## 5. Coffre

**Remplacé le 26 décembre 2026 (demande de Paul, 0.12.0) : une note du coffre a une étagère
comme les autres**, visible dans son rayon même coffre fermé. Le nom de l'étagère est donc
en clair, comme le titre. Passer au coffre ne touche plus à l'étagère. JEV ne reçoit
toujours jamais une note du coffre : l'exclusion est dans
`ThemeClassificationFeature.candidates`, plus dans la barre des rayons. Une 0.11.0 qui lit
une telle note garde la date sans le nom ; à égalité de date le nom l'emporte, et les
fichiers des notes du coffre sont relus une fois après la mise à jour
(`NextcloudSyncState.forgetVaultNotes`). Une 0.11.0 qui met une note au coffre retire
encore son étagère partout. Règle d'origine, pour mémoire :

Aujourd'hui une note du coffre n'a jamais de thème : NoteStore.swift:549 et
ThemeClassificationFeature.swift:56 l'excluent, et ThemeSorter aussi (NoteStore.swift:564).
Le nom d'une étagère (« Argent & papiers ») dit déjà quelque chose. La règle :

- une note du coffre a toujours `shelf = null` dans la base et sur le fil ;
- un thème reçu pour une note du coffre est ignoré ;
- une note qui passe au coffre perd son thème, avec `shelfUpdatedAt = maintenant` pour que
  le retrait se propage ;
- une ligne `thème :` déjà dans un texte chiffré y reste : c'est du texte chiffré, la
  migration ne l'ouvre pas.

## 6. Export et import

- **Export JSON** : les deux clés arrivent seules, car l'export passe par `CloudNoteDTO`
  (NoteExport.swift:20-24).
- **Export Markdown** : on ajoute `thème : X` en dernière ligne, avant les pièces jointes.
  Le fichier ressemble à ceux d'aujourd'hui et se réimporte tel quel.
- **Import** (Nextcloud Notes, fichiers, Apple Notes) : une ligne de thème, ou le dossier
  Apple Notes, remplit `shelf` au lieu d'écrire une ligne (NoteImportService.swift:223-227
  et 274-275).

## 7. Risques

1. Flotte mélangée : une 0.7.0 voit ses thèmes disparaître de sa liste, et « Ranger avec
   JEV » y réécrit des lignes. Une 0.7.0 restée hors ligne peut faire revenir un ancien
   thème.
2. La première synchro envoie toutes les notes rangées, une fois. Elles sont lues une
   fois sur les autres appareils.
3. Côté Android, des noms de colonnes trompeurs. Un test verrouille le hachage du schéma.
4. L'absorption d'une ligne tapée pendant la frappe : le curseur ne doit pas sauter (Q4).

## 8. Tests et vecteurs à ajouter

- `docs/vectors/shelves-v1.json`, partagé par le Mac, l'iPhone et Android, en trois parties :
  - `migrate` : texte, thème, dates, et les cas coffre, note supprimée, « theme: dark » et
    ligne répétée ;
  - `merge` : le texte gagne d'un côté et le thème de l'autre, clés absentes, égalités ;
  - `wire` : JSON avec et sans les clés, `null` explicite, empreinte d'une note sans thème
    égale à celle de la 0.7.0.
- Un faux serveur Nextcloud : après la migration, seules les notes rangées partent. Un
  deuxième appareil n'envoie rien. Une copie écrite par une 0.7.0 garde le thème.
- Wi-Fi : un téléphone récent face à un faux Mac en 0.7.0 (puis l'inverse) ne renvoie pas
  les notes en boucle.
- GRDB : une base passée par `v4_shelf` reste lisible et modifiable par le code de la 0.7.0.
- Room : le hachage du schéma est égal à celui de la 0.7.0.
- theme-lines.json reste valable pour l'absorption et l'export Markdown.

## 9. Travail estimé

Mac et iPhone : 1,5 jour (modèle, migration, DTO, fusion, liste, menu, import et export).
Android : 1,5 jour. Vecteurs et tests : 1 jour. Essai sur une vraie flotte mélangée :
une demi-journée. **Total : 4 à 5 jours.**

## 10. Questions pour Paul

1. **Android : réutiliser les colonnes `aiSummary` et `aiLastProcessedAt` ?** —
   *Recommandé : oui.* Pas de changement de schéma, donc rien n'est effacé, même en
   revenant à la 0.7.0.
2. **Retirer les lignes tout de suite à la migration (+1 ms, un envoi par note rangée) ?**
   — *Recommandé : oui.* L'autre choix, attendre la prochaine modification de chaque note,
   laisse dans le texte des lignes qui ne disent plus le vrai thème.
3. **Mettre à jour tous les appareils ensemble, et ne pas lancer « Ranger avec JEV » sur
   une 0.7.0 ?** — *Recommandé : oui.* La flotte mélangée fonctionne, mais ses thèmes y
   sont fragiles.
4. **Taper `thème : X` dans une note reste-t-il un raccourci ?** — *Recommandé : oui.* La
   ligne est absorbée quand on quitte la note, pas pendant la frappe.
5. **Où mettre le thème dans l'export Markdown ?** — *Recommandé : une dernière ligne
   `thème : X`,* plutôt qu'un en-tête YAML ou un dossier par étagère.

## 11. Ce qui a été fait (22 décembre 2026)

Les cinq réponses recommandées, sur le Mac, l'iPhone et Android.

**Retour à la 0.7.0 (GRDB), le point ouvert du §1.** GRDB 7.10.0
(Package.resolved). `DatabaseMigrator.runMigrations` ne regarde que les migrations
qu'il connaît : une migration inconnue (`v4_shelf`) n'arrête rien, rien n'est
rejoué, rien n'est effacé, **tant que `eraseDatabaseOnSchemaChange` est faux**
(c'est le cas dans la 0.7.0 et ici). Vrai, `hasSchemaChanges` verrait la migration
inconnue et la base serait effacée. Deux tests le prouvent
(`ShelfDatabaseTests`) : une base passée par `v4_shelf`, rouverte par un migrateur
qui n'a que v1, v2_sync et v3_ai, modifiée et complétée avec les seules colonnes
de la 0.7.0, garde ses étagères et se rouvre ensuite sans rien rejouer ; avec
`eraseDatabaseOnSchemaChange = true`, la même base serait vidée.

**Format.** `CloudNoteDTO` porte `shelf` et `shelfUpdatedAt`, toujours écrits,
`null` compris (encodage écrit à la main en Swift, `JSONObject.NULL` sur Android).
Une copie sans aucune des deux clés est une copie 0.7.0 (`shelf == nil`). Un nom
reçu pour une note du coffre est ignoré. L'empreinte ne les prend que si
`shelfUpdatedAt` n'est pas nul. Wi-Fi v2 : mêmes champs ; `lan-sync-v2.json` a
été régénéré (corps de note au nouveau format, mêmes clés et nonces).

**Fusion** (`NoteShelves.mergedVersion`) : le texte comme avant, l'étagère à part.
Envoi (`shouldUploadLocal(…, policy:)`) : texte gagnant, ou étagère gagnante ;
copie sans les clés : Nextcloud renvoie une fois une note rangée, le Wi-Fi jamais.

**Migration.** Mac et iPhone : dans la migration GRDB `v4_shelf` elle-même (même
transaction, avant toute lecture), puis rejouée à chaque ouverture de la base
(`DatabaseManager.migrate`). Elle lit des lignes brutes (id, texte, date) : une
ligne illisible est laissée telle quelle, elle n'arrête ni `v4_shelf` ni
l'ouverture. Android : `ShelfMigrationGate`, une fois par processus à chaque
lancement, attendue avant chaque synchro Nextcloud et Wi-Fi, sauvegarde et
restauration (le repère `shelvesMigratedV1` ne fait plus que dire qu'elle a
tourné). Des deux côtés, seules les notes jamais rangées (`shelfUpdatedAt` nul)
sont prises : rejouée, elle ne change rien. Rejouée à chaque lancement, elle
reprend une ligne écrite entre-temps par une 0.7.0 (retour en arrière, base
restaurée) ou tapée avant que l'app ne soit tuée, avec le même résultat sur chaque
appareil (date de la version + 1 ms, même appareil).

**Absorption d'une ligne `thème : X`** (revue du 22 décembre au soir). Trois
conditions, les mêmes pour la migration, la passe du lancement, la ligne tapée, la
création d'une note, l'import et les copies 0.7.0 reçues :
- **note de texte ordinaire** (`NoteShelves.takesThemeLines`) : jamais dans une
  note code, math, liste, minuteur ou du coffre, dont le texte reste toujours
  intact (`theme: dark`, `thème : Maison` d'une liste) ;
- **nom exact** (`NoteShelves.exactName`) : la dernière ligne de thème du texte
  décide, et son nom écrit doit être déjà normalisé (pas d'espaces à resserrer,
  40 caractères au plus, pas d'espace autre que l'espace ordinaire). Sinon la
  ligne reste du texte, au caractère près (`Thème : la liberté chez Camus,
  dissertation…`), et la note n'a pas d'étagère par elle. Seules les lignes
  exactes de ce nom quittent le texte ;
- **nouvelle** par rapport au texte d'avant (`absorb(content, previous:)`) :
  plus de lignes exactes de ce nom qu'avant.

Une note de texte ordinaire dont la seule ligne est `theme: dark` reçoit donc
l'étagère « dark » (ce que la 0.7.0 montrait), dite dans l'aide. Cas :
en quittant la note (le texte à l'ouverture sert de départ), à la création d'une
note avec du texte (barre ⌘K, partage), à la synchro pour une copie sans les clés
qui gagne. Une copie *avec* les clés n'est jamais absorbée : la ligne tapée sur un
appareil récent attend que son auteur quitte la note. L'import ne prend qu'une
**dernière** ligne (`NoteShelves.finalLine`), celle qu'écrit l'export Markdown ;
ailleurs une telle ligne reste du texte.

**Dates de rangement** (`NoteShelves.stamp`) : un rangement fait ici (menu,
JEV, ligne tapée, passage au coffre) est daté `max(maintenant, précédente + 1 ms)` :
un nouveau choix l'emporte toujours, même sur une date venue d'une horloge en avance.

**Absorption atomique sur Android.** `NoteRepository.absorbTypedThemeLine`
relit la note, refait le calcul contre le texte d'ouverture et écrit texte et
étagère dans une seule transaction ; rien si une synchro a remplacé le texte, si
la note a été supprimée (elle ne revit jamais) ou passée au coffre. Le Mac et
l'iPhone le faisaient déjà (`Note.absorbTypedShelfLine`).

**Insertion d'une image ou d'une note vocale** : une ligne de thème reste à sa
place (elle n'est plus déplacée en fin de texte). Vecteurs `image-text.json`,
`voice-transcripts.json`, `theme-lines.json` mis à jour.

**Note vide** : une note qui n'a plus qu'une étagère (texte vide après absorption)
n'est pas jetable (`isDisposable`, `EmptyNotes`, et la suppression relue en base).
Android : `shelfName` exige aussi `shelfUpdatedAt` (une valeur restée dans
`aiSummary` sans date n'est pas une étagère).

**Export Markdown** : la ligne finale n'est écrite que pour une note de texte ; une
note à mode n'en a pas (l'import la laisserait dans son texte), son étagère n'est
que dans le JSON.

**Recherche sémantique** : le nom de l'étagère s'ajoute au texte indexé (titre,
texte, étagère). Sans étagère le texte est celui d'avant, au caractère près ; les
clés du cache ne changent pas (note, modèle), une étagère changée réindexe la note.

**Lecteurs du thème.** ThemeSorter (l'étagère apprend aux autres notes, une
ligne du texte non), regroupement par rayon, feuille « Thème… », « Ranger avec
JEV » (candidates : sans étagère ; écrit l'étagère seule), recherche (Mac,
iPhone : le nom de l'étagère est cherchable), export Markdown, import Apple
Notes, fichiers et Nextcloud Notes. Pas de widget dans l'app.

Fichiers principaux : `Sources/AlphaNote/Models/NoteShelves.swift`,
`Note.swift`, `Sync/SyncModels.swift`, `Sync/SyncEngine.swift`,
`Database/DatabaseManager.swift`, `ViewModels/NoteStore.swift`,
`Android/…/domain/NoteShelves.kt`, `model/Note.kt`, `sync/SyncModels.kt`,
`data/NoteDao.kt`, `data/NoteRepository.kt`, `data/ShelfMigration.kt`,
`ui/screens/NoteViewModel.kt`. Vecteurs : `docs/vectors/shelves-v1.json`
(merge, absorb, importFinalLine, migrate, sync, upload, stamp, markdown, wire).
`Note.saveFromSync` (Mac, iPhone), qui n'avait plus d'appelant, est retiré ; ses
tests passent par `mergeFromSync`.

**Limites connues.**
- Une ligne tapée puis l'app tuée avant de quitter la note : reprise au lancement
  suivant si la note n'a jamais été rangée (passe du lancement) ; sinon elle reste
  dans le texte (elle fait partie du texte de départ à la réouverture). Il suffit
  de la retaper ou de passer par « Thème… ».
- Mac et iPhone : un texte changé par une synchro pendant que la note est ouverte
  ne déplace pas le texte de départ (Android, si) : une ligne tapée sur un autre
  appareil récent peut être absorbée ici aussi en quittant la note ; les deux
  résultats sont identiques et convergent.
- Les doublons de « Tri à faire » ne comparent plus l'étagère (elle n'est plus
  dans le texte) : deux notes identiques sur deux étagères sont des doublons.
- Android n'a pas d'import de fichiers : `finalLine` y est testé mais pas appelé.
