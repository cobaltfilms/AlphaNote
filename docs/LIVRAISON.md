# Livraison d'AlphaNote

Trois briques, un même cœur : `swift build` + `swift test` sont écrits une fois
dans `scripts/test.sh`, réutilisés par la validation, la CI et la livraison.

| Besoin | Commande |
|--------|----------|
| Build + tests rapides en local | `scripts/test.sh` |
| Validation pré-fusion (build+tests, build release, `.app`+zip ad hoc, garde-fou secrets) | `scripts/validate.sh` |
| CI (tout push dans le dépôt, ou à la main ; jamais le code d'un fork) | `.gitea/workflows/ci.yml` → appelle `scripts/test.sh` |
| `.app` local (signature ad hoc) | `scripts/build-app.sh <version> [--zip]` |
| `.app` publiable (Developer ID, notarisé, agrafé) | `scripts/build-app.sh <version> --zip --release` |
| Contrôler un `.app` ou un zip avant publication | `scripts/check-macos-signature.sh <app|zip>` |
| Livrer une version macOS (tag + release GitHub + appcast) | `scripts/release.sh <version> "notes"` |
| Livrer une version Android (APK signé par la clé de release, contrôlé) | `scripts/release-android.sh <version> "notes"` — voir `docs/ANDROID-SIGNING.md` |

## Chaîne de livraison macOS

```bash
scripts/release.sh 1.0.0 "Notes de version"   # requiert `gh` connecté au compte cobaltfilms
git add appcast.json && git commit -m "release: 1.0.0" && git push
```

`release.sh` :
- lance `validate.sh` (ne livre que si tout passe) ;
- reconstruit l'app avec `build-app.sh --release` : identité « Developer ID
  Application » de l'équipe `58NDAKGRPT` obligatoire, runtime renforcé,
  horodatage, code imbriqué signé d'abord (jamais `--deep`), entitlements
  limités au micro et aux Apple Events (`scripts/AlphaNote.entitlements`),
  notarisation (`notarytool`, profil `AlphaSub-notary` partagé par la suite)
  puis agrafage du ticket ;
- contrôle le zip avec `check-macos-signature.sh` (refuse l'ad hoc, une autre
  équipe, l'absence de runtime renforcé ou de ticket, tout entitlement de
  relâchement, un refus de Gatekeeper) **avant** de taguer quoi que ce soit ;
- crée le tag `v1.0.0`, la release GitHub avec le zip, puis publie
  `appcast.json` sur GitHub.

Profil de notarisation, une fois, dans Terminal (pas en SSH) :

```bash
xcrun notarytool store-credentials "AlphaSub-notary" --team-id 58NDAKGRPT --apple-id <identifiant Apple>
```

## Côté app

L'app lit `https://raw.githubusercontent.com/cobaltfilms/AlphaNote/main/appcast.json`
(Réglages › Mises à jour), compare sa version à celle de l'appcast, et :

- n'accepte qu'une adresse `https://github.com/cobaltfilms/AlphaNote/releases/download/<tag>/<fichier>.zip` ;
- vérifie l'app téléchargée avec `SecStaticCodeCheckValidityWithErrors`
  (toutes architectures, code imbriqué, validation stricte) contre l'exigence
  « Developer ID + même identifiant + même équipe que l'app en cours +
  notarisée », puis la revérifie (`codesign -R`) une fois copiée en place ;
- ne retire pas la quarantaine (inutile pour une app notarisée) ;
- ne quitte pas s'il ne peut pas se remplacer là où il tourne (App
  Translocation, dossier ou bundle non inscriptible, volume en lecture seule) :
  il ouvre la page de la version et dit pourquoi ; si le script d'installation
  échoue malgré tout (déplacement, copie, signature, relance), il relance
  l'app qui était installée ;
- refuse un paquet qui n'est pas plus récent que l'app en cours : une ancienne
  version, signée et notarisée elle aussi, ne se réinstalle pas par ce canal ;
- si l'app en cours n'est pas signée Developer ID (build local ad hoc de ce
  code), n'installe rien : elle ouvre la page de la release.

**Les 0.6.2 et antérieures n'ont pas ce code.** Leur updater télécharge
l'adresse donnée par l'appcast et l'installe sans vérifier de signature (il
retire même la quarantaine). Elles passeront donc d'elles-mêmes à la première
version Developer ID : c'est le dernier saut non authentifié, que rien ne peut
corriger après coup dans les versions déjà installées. D'ici là, l'appcast et
les releases GitHub restent ce qui les protège (2FA du compte, pas de jeton
qui traîne).

Passer d'une signature ad hoc à Developer ID change l'identité de l'app pour le
trousseau : macOS redemande une fois l'accès au mot de passe Nextcloud.
