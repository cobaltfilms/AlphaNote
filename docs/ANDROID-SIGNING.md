# Signature des APK Android

Les APK publiés de 0.2.1 à 0.6.2 sont signés par la **clé de debug Android** du
Mac de release (`CN=Android Debug`, SHA-256 `36d965cf…458b30`). Tout APK signé
par cette clé est accepté comme mise à jour par les téléphones qui ont AlphaNote :
quiconque obtient ce fichier peut leur pousser une version piégée.

Depuis ce changement :

- le build Gradle de release **échoue** sans clé de release (pas de repli sur la
  clé de debug ; un `keystore.properties` qui désigne `debug.keystore` ou
  l'alias `androiddebugkey` est refusé) ;
- `scripts/release-android.sh` ne publie un APK que si
  `scripts/check-android-signature.sh` y trouve le certificat dont l'empreinte
  est en tête de `Android/release-signing-cert.sha256`. Tant que ce fichier
  contient l'emplacement réservé, aucune release Android ne sort.

## 1. Créer la clé de release (une fois, hors ligne)

Sur le Mac, Wi-Fi coupé de préférence, **hors du dépôt** :

```bash
mkdir -p ~/AlphaNoteKeys && chmod 700 ~/AlphaNoteKeys
keytool -genkeypair -v -storetype PKCS12 \
  -keystore ~/AlphaNoteKeys/alphanote-release.jks -alias alphanote \
  -keyalg RSA -keysize 4096 -validity 10950 \
  -dname "CN=AlphaNote, O=Cobalt Films, C=BE"
chmod 600 ~/AlphaNoteKeys/alphanote-release.jks
```

- Mot de passe : long, dans le gestionnaire de mots de passe, jamais dans un
  fichier du dépôt ni dans un message.
- Sauvegarde : deux copies chiffrées hors ligne (clé USB chiffrée, coffre).
  **Perdre cette clé = plus aucune mise à jour possible** pour les installations.
- Ne pas réutiliser `~/.alphanote/android-release.jks` sans savoir d'où il vient
  et si son mot de passe a déjà traîné dans un fichier ; dans le doute, clé neuve.

## 2. La déclarer au build

`~/.alphanote/keystore.properties` (ou le fichier désigné par
`ALPHANOTE_KEYSTORE_PROPS`), **mode 600** :

```properties
storeFile=/Users/<vous>/AlphaNoteKeys/alphanote-release.jks
storePassword=…
keyAlias=alphanote
keyPassword=…
```

Puis `chmod 600 ~/.alphanote/keystore.properties` et supprimer la copie
`~/.alphanote/debug.keystore.backup`.

## 3. Publier l'empreinte du certificat

```bash
keytool -J-Duser.language=en -list -v -keystore ~/AlphaNoteKeys/alphanote-release.jks -alias alphanote | grep 'SHA256:'
```

(`-J-Duser.language=en` : sur un Mac en français, keytool écrit « SHA 256: » et
le `grep` ne trouverait rien.)

Remplacer la ligne réservée de `Android/release-signing-cert.sha256` par cette
empreinte (deux-points tolérés), et committer : une empreinte est publique.

## 4. Rotation : garder les installations existantes à jour

Android refuse une mise à jour signée par une autre clé. La rotation de clé
(schéma de signature v3, Android 9+) le permet : l'ancienne clé signe une fois
une « lignée » qui désigne la nouvelle.

```bash
# Une fois : ancienne clé (debug) -> nouvelle clé (release).
apksigner rotate --out ~/AlphaNoteKeys/alphanote.lineage \
  --old-signer --ks ~/.android/debug.keystore --ks-key-alias androiddebugkey \
  --new-signer --ks ~/AlphaNoteKeys/alphanote-release.jks --ks-key-alias alphanote
apksigner lineage --in ~/AlphaNoteKeys/alphanote.lineage --print-certs -v
```

Vérifier que l'ancien signataire n'a **pas** la capacité *rollback* (sinon un
APK signé par la seule ancienne clé resterait accepté après la rotation).

Ajouter l'empreinte de l'ancienne clé en **deuxième** ligne de
`Android/release-signing-cert.sha256` (ancêtre admis, jamais signataire
actuel) :

```
<empreinte de la clé de release>
36d965cf25b73422bd3b49ebf9f757c2c549f824b2509a609ac9fdc5e9458b30
```

Chaque release Android, tant que des installations antérieures existent :

```bash
ALPHANOTE_SIGNING_LINEAGE=~/AlphaNoteKeys/alphanote.lineage \
ALPHANOTE_OLD_KS=~/.android/debug.keystore ALPHANOTE_OLD_KS_ALIAS=androiddebugkey \
ALPHANOTE_NEW_KS=~/AlphaNoteKeys/alphanote-release.jks ALPHANOTE_NEW_KS_ALIAS=alphanote \
scripts/release-android.sh 0.7.0 "Notes…"
```

Le script re-signe l'APK (ancienne clé puis nouvelle, `--rotation-min-sdk-version 28`)
et vérifie le résultat. Dès que l'ancienne empreinte est en deuxième ligne,
`check-android-signature.sh` **refuse un APK sans la lignée** : lancer
`release-android.sh` sans ces variables ne publie donc rien, au lieu de sortir
un APK signé par la seule clé de release que les téléphones déjà équipés
refuseraient d'installer (test : `scripts/test-check-android-signature.sh`,
clés jetables). Limite : Android 8.0/8.1 (API 26-27) ne connaît pas la
rotation et continue de vérifier l'ancienne clé ; passer `minSdk` à 28 dans une
version ultérieure pour la retirer. Une fois la rotation faite, ranger
`~/.android/debug.keystore` hors ligne avec la clé de release.

Sans rotation (choix possible) : les téléphones doivent désinstaller puis
réinstaller AlphaNote ; les notes non synchronisées (Nextcloud ou Wi-Fi) sont
perdues.
