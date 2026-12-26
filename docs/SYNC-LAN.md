# Synchro directe sur le réseau local — protocole 2 (chiffré)

Le Mac et le téléphone Android se synchronisent directement quand ils sont sur le
même Wi-Fi. Nextcloud reste le repli quand ils ne le sont pas. Rien ne sort du
réseau local, conformément à `GOALS.md` (local-first).

Depuis le protocole 2, tout ce qui circule est chiffré et authentifié : les
notes, mais aussi ce qui prouve qui parle. Le protocole 1 (versions jusqu'à
0.6.2) envoyait les notes et un jeton d'accès en clair ; il est retiré.

> **Après la mise à jour, il faut appairer de nouveau.** Les appairages du
> protocole 1 sont effacés des deux côtés (sur le téléphone au premier
> lancement ; sur le Mac dès que la synchro Wi-Fi démarre ou que ses réglages
> s'ouvrent), et les routes `/v1/…` répondent `410` dans tous les cas. Les deux appareils doivent être à jour : une version
> 0.6.2 ne peut plus se synchroniser en Wi-Fi avec une version plus récente.

Code : `Sources/AlphaNote/Sync/LANSync.swift` et `LANSyncCrypto.swift` (Mac),
`Android/…/sync/LanSync.kt` et `LanCrypto.kt` (téléphone).

## Modèle de menace

Qui est en face : toute personne ou tout appareil sur le même réseau local
(Wi-Fi partagé, invité, appareil compromis), qui peut écouter le trafic, le
modifier, le rejouer, et annoncer un faux service Bonjour au nom du Mac.

Ce que le protocole garantit contre lui :

| Menace | Réponse |
|---|---|
| Lire les notes en écoutant le Wi-Fi | Chaque requête et chaque réponse est chiffrée (AES-256-GCM). |
| Voler un jeton et s'en servir | Il n'y a plus de jeton. La clé d'appairage ne circule jamais ; elle sert à authentifier chaque ouverture de session. |
| Se faire passer pour le Mac (même nom Bonjour) | Le téléphone n'ouvre une session qu'avec un Mac qui prouve connaître la clé d'appairage ; sinon il n'envoie aucune note. |
| Se faire passer pour le téléphone | Le Mac n'ouvre une session que sur preuve de la clé d'appairage. |
| S'appairer à la place du téléphone, ou intercepter l'appairage | Le code d'appairage (80 bits, à usage unique, 5 minutes, 5 essais) authentifie l'échange de clés dans les deux sens. |
| Deviner le code hors ligne à partir du trafic capté | 2⁸⁰ codes, étirés par PBKDF2 (100 000 tours). Et la clé d'appairage dépend aussi d'un échange ECDH éphémère : même le code connu après coup ne la donne pas. |
| Rejouer une requête captée (renvoyer une vieille note, relire la liste) | Compteur strictement croissant par session, lié au chiffrement ; clés neuves à chaque session. |
| Modifier une requête ou une réponse, ou servir la réponse d'une autre requête | Étiquette GCM ; la session, le sens et le compteur sont des données associées. |
| Déchiffrer plus tard le trafic enregistré, après le vol d'un appareil | Les clés de session viennent d'un ECDH éphémère : la clé d'appairage seule ne les redonne pas. |
| Saturer le Mac (connexions ouvertes, gros corps) | 8 connexions au plus (la plus ancienne cède la place), 30 s chacune, en-têtes ≤ 16 Kio, corps ≤ 8 Kio ; jusqu'à 5 Mio seulement pour une session ouverte, vérifiée sur les en-têtes avant de lire le corps. |
| Saturer ou bloquer le téléphone (réponse énorme, réponse au compte-gouttes) | Réponses lues ≤ 16 Kio avant authentification du Mac, ≤ 16 Mio ensuite ; durée totale bornée (8 s pour une ouverture, 60 s pour une requête) ; pas de redirection, pas de proxy. |
| Atteindre le serveur depuis un autre réseau | L'écoute n'accepte que le lien local (`acceptLocalOnly`), jamais le cellulaire. |
| Faire écrire ou supprimer hors du dossier d'AlphaNote par un UUID piégé | UUID validés à l'entrée (`NoteIdentifier`), voir N1. |

Ce qu'il ne couvre pas :

- **Les métadonnées** : quelqu'un sur le Wi-Fi voit qu'une synchro a lieu, entre
  quelles adresses, quand, et le volume échangé. Le nom du Mac (Bonjour) et
  l'identifiant du téléphone (`deviceId`, un UUID aléatoire) passent en clair.
- **Le déni de service** : qui contrôle le réseau peut toujours empêcher la
  synchro (brouiller, couper, répondre à la place du Mac par des erreurs). Le
  téléphone le signale ; il n'envoie rien.
- **Un appareil compromis** : la clé d'appairage est dans le trousseau du Mac
  et dans le Keystore d'Android. Qui a la main sur l'un des deux appareils a de
  toute façon les notes.
- **Le code d'appairage montré à un tiers** pendant ses 5 minutes de validité :
  il vaut autorisation d'appairer.
- **Les pièces jointes** (images, notes vocales) : elles ne passent pas par le
  Wi-Fi, seulement par Nextcloud.

## Briques

Rien que les bibliothèques du système : CryptoKit et CommonCrypto sur le Mac,
`java.security` / `javax.crypto` sur Android (HKDF y est écrit à la main, vérifié
contre la RFC 5869).

- ECDH sur P-256, clés éphémères ; clé publique au format X9.63 non compressé
  (65 octets), vérifiée (point de la courbe) à la réception.
- HKDF-SHA256, HMAC-SHA256, PBKDF2-HMAC-SHA256.
- AES-256-GCM, étiquette de 16 octets, nonce de 12 octets = `00000000 ‖ compteur`
  (8 octets, gros-boutiste). Une clé par sens et par session : un nonce ne sert
  qu'une fois.

Notations : `label(x)` = les octets UTF-8 de `AlphaNote-LAN-v2 x` ;
`frame(a, b, …)` = chaque partie précédée de sa longueur sur 4 octets
(gros-boutiste) ; `‖` = concaténation. Dans le JSON, les octets sont en base64
standard, sauf `serverId` et `sessionId` (hexadécimal minuscule).

## Découverte

- Le Mac s'annonce en Bonjour avec le type `_alphanote._tcp`, sous le nom de la
  machine, avec deux attributs TXT : `v=2` et `id=<serverId>` (16 octets
  aléatoires tirés une fois, publics). Il ne s'annonce que si la synchro réseau
  est activée (Réglages › Synchronisation › Réseau local).
- Le téléphone cherche ce service avec `NsdManager` au moment de synchroniser.
  Il écarte les services dont l'`id` annoncé n'est pas celui de son Mac, puis
  essaie d'ouvrir une session avec chacun des autres : seul le vrai Mac y
  parvient. Le nom et l'`id` ne servent qu'à chercher ; ils n'authentifient rien.

## Appairage (une seule fois)

1. Sur le Mac : « Appairer un téléphone » affiche un code de 16 caractères
   (`XXXX-XXXX-XXXX-XXXX`, base32 de Crockford : 80 bits aléatoires).
2. Sur le téléphone : Réglages › Mac sur le Wi-Fi, saisir le code, « Appairer ».
   Majuscules, tirets et espaces sont indifférents ; O vaut 0, I et L valent 1.

Les deux côtés calculent `codeKey = PBKDF2(code canonique, sel = label("pairing code"), 100 000 tours, 32 octets)`.

**Demande** — `POST /v2/pair`, JSON :
`{ v: 2, deviceId, deviceName, clientKey, clientNonce, tag }`

- `clientKey` : clé publique éphémère du téléphone ; `clientNonce` : 16 octets.
- `T1 = frame(label("pair"), deviceId, deviceName, clientKey, clientNonce)`
- `tag = HMAC(HKDF(codeKey, sel = label("salt"), info = label("pair client tag")), T1)`

Le code ne circule pas. L'étiquette prouve que le téléphone le connaît et lie sa
clé éphémère : la remplacer en route invalide la demande.

**Réponse** — `{ serverKey, serverNonce, serverId, serverName, tag }`

- `T2 = frame(label("pair accept"), T1, serverKey, serverNonce, serverId, serverName)`
- `Z` = secret ECDH (coordonnée X, 32 octets)
- `HKDF(Z ‖ codeKey, sel = SHA-256(T2), info = label("pairing"), 64 octets)` donne
  la **clé d'appairage** (32 premiers octets) puis la clé de confirmation.
- `tag = HMAC(clé de confirmation, T2)`

Le téléphone vérifie l'étiquette : elle prouve que celui qui répond connaît le
code et a fait l'échange ECDH. Sans elle, il n'enregistre rien.

Le téléphone ne sait pas d'avance lequel des services annoncés est son Mac :
il envoie sa demande à chacun (une fois par adresse) et retient celui qui
prouve connaître le code. Les autres n'y apprennent que l'identifiant et le nom
du téléphone, et une étiquette dont on ne peut rien tirer sans le code. Un autre
Mac qui aurait son propre code en cours y perd un de ses cinq essais.

Règles côté Mac :
- le code expire après 5 minutes et ne sert qu'une fois ;
- après 5 demandes à l'étiquette fausse, il est invalidé ;
- la clé d'appairage va dans le trousseau (un élément `be.cobaltfilms.alphanote.lan-sync`),
  jamais dans les préférences ; la liste des téléphones (`lanPairedDevicesV2`)
  ne contient que leur identifiant, leur nom et la date ;
- « Retirer » efface la clé et ferme les sessions du téléphone ;
- le trousseau est lu au démarrage de la synchro Wi-Fi, pas à l'arrivée d'une
  requête. S'il refuse, les requêtes venues du réseau ne le sollicitent plus
  pendant 15 minutes (`503`) : n'importe qui peut en envoyer au nom d'un
  téléphone appairé, dont l'identifiant est public.

Côté téléphone, la clé est chiffrée par une clé du Keystore d'Android
(emplacement `lan2` de `SecurePasswordStore`), jamais écrite en clair. Si le
Keystore refuse, l'appairage n'est pas enregistré : le téléphone le dit et
reste non appairé. Le Mac, qui a déjà enregistré le téléphone, le remplace au
prochain appairage (même `deviceId`).

Réponses d'erreur : `403 {"error":"code"}` (pas de code actif, expiré, épuisé ou
étiquette fausse), `400` (demande mal formée), `503 {"error":"storage"}`
(trousseau inaccessible : rien n'est enregistré, le code est consommé ; le
téléphone le dit).

## Session (à chaque passe de synchro)

**Ouverture** — `POST /v2/session`, JSON :
`{ v: 2, deviceId, clientKey, clientNonce, tag }`

- `H1 = frame(label("session"), deviceId, clientKey, clientNonce)`
- `tag = HMAC(HKDF(clé d'appairage, sel = label("salt"), info = label("session client tag")), H1)`

**Réponse** — `{ serverKey, sessionId, tag }`

- `H2 = frame(label("session accept"), H1, serverKey, sessionId)`
- `HKDF(Z, sel = clé d'appairage, info = label("session keys") ‖ SHA-256(H2), 96 octets)`
  donne la clé téléphone → Mac, la clé Mac → téléphone, la clé de confirmation.
- `tag = HMAC(clé de confirmation, H2)`

Le téléphone vérifie l'étiquette avant d'envoyer quoi que ce soit : c'est là que
le Mac est authentifié. Un téléphone inconnu et une étiquette fausse reçoivent
la même réponse, `401 {"error":"unpaired"}`.

Une session vit 10 minutes au plus, en mémoire seulement ; 4 par téléphone, 32
au total. Quand la place manque, les sessions jamais utilisées partent d'abord,
puis les plus anciennes.

Une ouverture captée puis rejouée ne donne rien d'utilisable (il faut la clé
éphémère du téléphone). Tant que la session qu'elle a ouverte existe, le rejeu
est refusé (`409 {"error":"replay"}`) ; plus tard, il ne crée qu'une session
jamais utilisée, la première à céder sa place. Un flot de rejeux reste un déni
de service, comme toute saturation du réseau.

## Requêtes chiffrées

`POST /v2/call/<sessionId>/<n>` — corps binaire :

- clair = `MÉTHODE chemin\n` puis le corps (`GET /notes\n`, `PUT /notes/<uuid>\n{…}`)
- chiffré avec la clé téléphone → Mac, nonce `n`, données associées
  `frame(label("request"), sessionId, n sur 8 octets)`

`n` commence à 1 et ne fait que croître. Le Mac refuse (`401 {"error":"session"}`)
une session inconnue ou expirée, un `n` déjà vu ou plus petit, un contenu qui ne
s'authentifie pas ; le compteur n'avance que pour une requête authentique. Sur
un `401`, le téléphone rouvre une session une fois et recommence.

Réponse `200`, corps binaire : clair = `statut\n` puis le corps, chiffré avec la
clé Mac → téléphone, même `n`, données associées
`frame(label("response"), sessionId, n)`. Le téléphone la refuse si elle ne
s'authentifie pas pour **sa** requête `n`.

Routes à l'intérieur du canal :

| Requête | Rôle |
|---|---|
| `GET /notes` | toutes les notes, supprimées comprises, au format `CloudNoteDTO` |
| `PUT /notes/<uuid>` | envoie une note ; réponse : la version qui fait autorité |

Le format d'une note est celui de la synchro Nextcloud (`schemaVersion` 1, dates
ISO 8601 à la milliseconde). Depuis le Lot E (étagères hors du texte), il porte
aussi `shelf` (nom de l'étagère ou `null`) et `shelfUpdatedAt` (date du dernier
rangement ou `null`), toujours écrits, `null` compris ; une note sans ces deux
clés vient d'une 0.7.0, qui ignore les clés inconnues (docs/ETAGERES-HORS-CONTENU.md,
docs/vectors/shelves-v1.json). Depuis la 0.12.0, une note du coffre a une étagère comme les autres, en clair comme son titre (une version plus ancienne ignore ce nom). L'UUID doit être un identifiant
(`^[a-z0-9_-]{1,100}$`, en minuscules : le disque d'un Mac ne distingue pas la
casse) et égal à celui du chemin, sinon `400`. Une note de
plus de 5 Mio est refusée ; le téléphone la saute et synchronise les autres.
Si le Mac n'a pas pu enregistrer une note (disque plein, base verrouillée), il
répond `503` au lieu de `200` : le téléphone la compte refusée et la renverra.

Filet de sécurité des notes sécurisées : une note du coffre dont le texte, sous
la ligne de titre, n'est pas chiffré (pas d'enveloppe `ANVAULT1` ; un cas
d'erreur, `exposesVaultText`) ne quitte jamais l'appareil qui la tient.

- Sur le Mac, `GET /notes` l'omet de la liste, sans le signaler.
- Si le téléphone envoie (`PUT`) une version de cette note et que celle du Mac
  l'emporte, le Mac ne renvoie pas la sienne : il répond
  `503 {"error":"enregistrement impossible"}` (comme une note qu'il n'a pas pu
  enregistrer). Si c'est la version du téléphone qui l'emporte, il l'enregistre
  et répond `200` comme d'habitude.
- Le téléphone compte ce `503` comme une note refusée (« refusée par le Mac »),
  garde sa version et la renverra à la passe suivante ; le reste de la passe
  continue. Toute version qui parle le protocole 2 fait de même : un `400`, un
  `413` ou un `503` intérieur compte comme une note refusée. Les versions du
  protocole 1 (0.6.2 et avant : HTTP en clair, sans statut intérieur) ne
  participent pas : leurs appairages sont effacés (voir plus haut).
- Le téléphone applique la même règle de son côté : il n'envoie jamais une
  telle note, et la compte « gardée sur le téléphone ».

La liste complète des notes doit tenir en 16 Mio : au-delà, le téléphone
s'arrête et le dit (la réponse est lue en entier avant de pouvoir être
authentifiée, il faut donc la borner) ; Nextcloud reste disponible.

Hors du canal, en clair, il ne reste que : `/v2/pair`, `/v2/session`,
`/v2/call/…`, `GET /v2/info` (`{"protocol":2}`) et des codes d'erreur.

## Fusion

Les deux côtés appliquent la même règle que la synchro Nextcloud
(`SyncEngine.resolveConflict` côté Mac, `SyncMergePolicy` côté Android) :
la version la plus récente gagne ; à égalité, l'identifiant d'appareil le plus
petit ; une suppression l'emporte sur une note active. Chaque note reçue est
relue et écrite en une seule transaction : une modification faite entre-temps
n'est jamais remplacée par une version plus ancienne.

L'étagère se fusionne à part (`NoteShelves.merge`) : le `shelfUpdatedAt` le plus
récent gagne ; à égalité, un nom l'emporte sur `null`, puis la plus petite clé
de thème. Une copie sans les clés n'a pas d'avis : l'étagère d'ici reste ; si
elle gagne sur le texte et apporte une nouvelle ligne `thème : X`, la ligne est
absorbée (texte + 1 ms, même appareil), seulement dans une note de texte
ordinaire et pour un nom exact (`NoteShelves.absorb`) : une note code, liste,
calcul ou minuteur, ou une phrase longue, garde son texte tel quel. Le téléphone envoie aussi une note dont
l'étagère l'emporte sur celle du Mac, mais **jamais** pour remettre une étagère
dans une copie sans les clés : face à un Mac en 0.7.0, chaque passe de 2 minutes
renverrait sinon toutes les notes rangées (`ShelfUploadPolicy.lan`).

Une passe côté téléphone :
1. ouverture de session avec le Mac appairé ;
2. `GET /notes`, fusion avec les notes locales, application des versions qui gagnent ;
3. `PUT` des notes locales qui doivent partir (celles qui l'emportent sur la
   copie du Mac, ou qu'il n'a pas : `shouldUploadLocal`), puis application de
   la réponse si elle diffère.

Les suppressions de plus de 30 jours (la durée de la synchro Nextcloud) ne
sont plus échangées : le Mac ne les liste plus et n'en recrée pas, le téléphone
ne les renvoie pas et les purge à la fin de la passe.

Déclenchement : 3 s après une modification, au retour de l'app au premier plan,
à l'ouverture, et toutes les 2 minutes tant que c'est activé. Une demande qui
arrive pendant une passe ne l'interrompt pas : une seule autre passe suit.

## Vérification

- `docs/vectors/lan-sync-v2.json` : un échange complet (appairage, session,
  requêtes) avec un aléa fixe, produit par le vrai serveur du Mac. Les tests des
  deux plateformes le recalculent à l'octet près à partir de ses entrées :
  `LANSyncVectorTests.swift` et `LanSyncVectorTest.kt`. Tout changement du
  protocole casse ces tests ; le fichier se régénère comme indiqué en tête du
  test Swift. Ses clés sont des valeurs de test publiques.
- `LANSyncTests.swift` : appairage (code faux, expiré, épuisé, demande modifiée),
  rejeu, falsification, expiration, retrait d'un téléphone, bornes HTTP.
- `LANSyncServerTests.swift` : le vrai serveur sur 127.0.0.1 (sans Bonjour).
- `LanSyncClientTest.kt` : le téléphone face à un Mac imposteur, à des réponses
  modifiées ou rejouées, et une passe complète.

## Limites connues

- **Saisie du code à la main** : 16 caractères. Un QR code à scanner demanderait
  l'appareil photo et une bibliothèque de lecture côté Android ; le protocole
  n'y changerait rien (le QR porterait le même code).
- **Un seul Mac par téléphone** : l'appairage garde le dernier Mac.
- **Même sous-réseau** : le Mac n'accepte que les connexions du lien local. Un
  téléphone sur un autre réseau routé vers le Mac (VLAN séparé, VPN) n'est pas
  servi, même s'il voit l'annonce Bonjour.
- **Les pièces jointes ne passent pas par le Wi-Fi** (Nextcloud seulement).
- **Pas de synchro à l'initiative du Mac** : le téléphone tire et pousse. Si le
  téléphone est éteint, rien ne part.
- **macOS seul** : l'iOS n'a pas de serveur.
- **Trousseau** : les versions publiées après la 0.6.2 sont signées Developer ID,
  une identité stable : macOS ne redemande l'accès au trousseau qu'une fois, au
  passage d'une version signée ad hoc (0.6.2 et avant) à la première version
  Developer ID, puis plus aux mises à jour. Un build local (ad hoc) change
  d'identité à chaque build et le redemande. Refuser rend la synchro Wi-Fi
  indisponible (`503`) sans effacer l'appairage ; refuser pendant un appairage
  le fait échouer sans rien enregistrer, et le Mac comme le téléphone le disent.
