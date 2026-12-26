# Réunions (0.11.0)

Enregistrer une réunion, garder sa transcription horodatée, en tirer un compte
rendu. Inspiré de Granola, sans bot, sans compte et sans serveur tiers.

## Décisions de Paul (26 décembre 2026)

1. **Son** : sur Mac, le micro **et** le son du Mac, sur deux pistes (« Moi »,
   « Les autres »). Sur téléphone, le micro.
2. **Audio gardé dans la note**, comme une note vocale (donc synchronisé par
   Nextcloud).
3. **Compte rendu automatique en local** à la fin, montré en aperçu. La
   transcription ne part vers JEV **que si on appuie** sur « Envoyer au serveur
   JEV » : sur Android, toujours sur demande. C'est la seule rédaction de
   l'app qui démarre sans demande ; elle ne s'étend à aucune autre note.
4. **Dans la 0.11.0** : Mac, iPhone, Android, import de fichiers audio (Mac et
   iPhone), serveur MCP local en lecture seule (Mac).

## Une réunion est une note

Une note de texte ordinaire. Ce que l'utilisateur y tape pendant la réunion est
à lui : l'app ne le réécrit jamais. À la fin s'ajoutent deux pièces jointes :

    ![audio](att:<uuid>.m4a)
    ![transcription](att:<uuid>.transcript.json)

La transcription n'est pas dans le texte (55 000 caractères par heure). Un
fichier joint ne change jamais : retranscrire crée un nouveau nom et remplace la
ligne. Jamais dans une note du coffre, un minuteur, un calcul, une liste ou du
code. Une note vide sans titre reçoit « Réunion du 26 décembre 2026, 14:05 ».

Fichier `.transcript.json`, version 1 : `audio`, `startedAt` (ISO 8601 UTC),
`duration` (s), `locale`, `segments` : `start`, `end` (s), `text`, et `who`
(`me` | `others`), absent quand il n'y a qu'une piste, et `voice` (à partir de
1) quand plusieurs personnes parlent sur la même piste. `voices` porte les noms
donnés par l'utilisateur (`{"2": "Karim"}`) ; sans nom, on lit « Voix 2 ».
Renommer crée un nouveau fichier, comme retranscrire. Une version inconnue n'est
pas lue.

Audio : AAC 16 kHz, 32 kbit/s par piste ; mono, ou stéréo avec Moi à gauche et
Les autres à droite (retranscrire garde ainsi qui parle).

## Rien ne se perd

Pendant l'enregistrement, chaque piste s'écrit au fil de l'eau en PCM brut
(16 kHz, 16 bits, mono, petit-boutiste, sans en-tête) dans un dossier de
travail privé, `meetings/<uuid>/`, avec `session.json`. Un `.m4a` interrompu est
illisible, du PCM brut ne l'est jamais. À l'arrêt : encodage, transcription,
ajout à la note, puis seulement suppression du dossier. Au lancement, tout
dossier restant (app quittée ou plantée) est terminé de la même façon.

Un micro branché ou débranché ne termine pas la réunion : la capture reprend sur
le nouveau, et le trou est comblé par du silence (les horodatages restent justes).

## Transcription

- Mac et iPhone, version 26 ou plus : `SpeechTranscriber` (fr, en, de, es, it…),
  sinon `DictationTranscriber` (nl), sur l'appareil. Le modèle de la langue est
  téléchargé par le système la première fois. Avant la version 26, l'audio est
  gardé et l'app dit pourquoi le texte manque.
- Le texte en direct (`fastResults`, moins d'une seconde de retard) n'est qu'un
  affichage. La transcription gardée est refaite depuis les pistes à la fin, avec
  le réglage précis : en direct, il attendait onze secondes avant de répondre.
- Android : le reconnaisseur du système, comme les notes vocales, en direct
  seulement (Android 13 ou plus). Après un arrêt brutal, l'audio est complet mais
  le texte s'arrête où l'app s'est arrêtée, et le message le dit.
- Sans casque, le micro réentend les participants : `withoutEcho` retire les
  passages du micro que le son du Mac dit au même moment.

## Qui parle

Deux pistes ne suffisent pas : deux personnes dans la même pièce partagent un
micro. Demandé par Paul après son premier essai (26 décembre 2026).

- Mac (macOS 15 ou plus) et iPhone : FluidAudio 0.18.8 (Apache-2.0), modèles
  pyannote Community-1 convertis pour Core ML, sur l'appareil. Seul le trait
  `Diarizer` est compilé : ni synthèse vocale, ni binaire précompilé.
- 21 Mo de modèles, téléchargés une fois de huggingface.co dans le dossier
  `models` de l'app. Aucun son ne part. Sans eux, le texte est gardé sans les
  voix, et le message le dit ; « Transcrire » réessaie.
- Calculé à la fin, sur chaque piste. Le texte en direct ne dit pas les voix.
- Le modèle dit quand chaque voix parle ; le code (`MeetingVoices`) rattache les
  mots : une phrase est à qui en dit 70 %, sinon elle est coupée. Une seule voix
  n'est pas numérotée. Une voix du micro faite surtout d'écho est retirée.
- Pas sur macOS 14, où Core ML fait planter ce calcul (FluidAudio nº 878).
- Android ne distingue pas les voix ; il montre et renomme celles d'une réunion
  enregistrée ailleurs.

Mesuré le 26 décembre 2026 (M4 Pro) : deux personnes réelles sur un micro,
76 s, toutes les phrases à la bonne voix ; quatre voix de synthèse, 3 min, une
réplique courte sur vingt et une mal attribuée ; une heure de son en 16 s et 1 Go de
mémoire au plus. Des voix qui se coupent la parole n'ont pas été mesurées.

## Compte rendu

Le modèle relève, le code assemble. La transcription est coupée en parties
(1 500 points de code : plus longues, les moteurs déforment ou oublient) ; pour chacune le moteur rend résumé, décisions, tâches,
questions avec leur réponse. Puis le code :
- retire les questions qui ont une réponse (sauf réponse remise à plus tard) ;
- ne garde un nom devant une tâche que si la transcription l'y lie : le moteur
  donne l'heure de la ligne où la tâche est prise, et cette personne doit y
  parler ou y être nommée ;
- assemble sans répétition ; seuls les résumés sont condensés par le modèle ;
- signale les nombres jamais entendus et les parties non lues ;
- écrit toujours le même Markdown, sous la ligne « Rédigé par …, à relire ».

Les lignes des notes de l'utilisateur qui parlent du passage l'accompagnent.
Rien n'est écrit sans « Ajouter à la note ». Mêmes consignes partout, montrées
dans Réglages › IA. Cas partagés : `docs/vectors/meetings-v1.json`.

Mesuré le 26 décembre 2026 (M4 Pro) : transcription 60 fois plus vite que la
parole ; compte rendu, 8 s par partie en local, 12 à 15 s avec JEV, soit (estimé)
5 min et 7 à 9 min pour une heure. Le modèle
local se trompe parfois sur une nuance : d'où l'aperçu, et JEV au choix.

Comparé le 26 décembre 2026 sur deux réunions inventées, trois à quatre personnes
nommées (jugé à la main) :

| | Apple Intelligence | JEV (Qwen3 8B) |
|---|---|---|
| Tâches avec le bon nom | 6 sur 10, 2 sur 7 | 8 sur 9, 7 sur 10 |
| Mauvais nom, ou tâche jamais décidée | 0, 2 | 0, 3 |
| Durée | 25 s, 17 s | 47 s, 36 s |

Avant la citation de l'heure, le code retirait 7 des 9 noms justes de JEV.

## Serveur MCP (Mac)

`AlphaNote.app/Contents/MacOS/AlphaNote --mcp`, sur stdio, coupé par défaut
(Réglages › IA). Lecture seule, réunions seulement (notes qui portent une
transcription), jamais le coffre, ni les notes supprimées. Outils :
`list_meetings`, `search_meetings`, `get_meeting`, `get_meeting_transcript`. Ce
que l'agent lit part chez son fournisseur : le réglage le dit.
