# CI d'AlphaNote (Gitea Actions)

La CI est calquée sur celle de cockpit : chaque **push dans ce dépôt** (toute
branche) et le lancement manuel déclenchent `.gitea/workflows/ci.yml`, qui
lance `swift build` puis `swift test`. Il n'y a **pas** de déclencheur
`pull_request` : le code d'une PR venue d'un **fork** n'est jamais exécuté
(voir « Note sécurité »). On la relit, puis on pousse sa branche dans le dépôt
pour la tester ; le statut du commit apparaît alors sur la PR.

## Pourquoi un runner macOS

AlphaNote est **macOS-only** (SwiftUI, AppKit, Security, Speech). Il ne compile
pas dans le conteneur Linux `ubuntu-latest` utilisé par cockpit. Le job vise donc
un runner **self-hosted sur macOS**, enregistré en **mode hôte** (label
`macos:host`) : les étapes s'exécutent directement sur le Mac, avec la chaîne
d'outils qui y est installée.

Le workflow cible `runs-on: macos`. Un runner enregistré avec `macos:host`
accepte ces jobs ; un job `ubuntu-latest` n'atterrira jamais sur ce Mac.

## Pré-requis sur le Mac

- Xcode **ou** les Command Line Tools (`xcode-select --install`) → `swift --version` répond.
- `git`.
- Le Mac doit rester allumé et connecté à `git.cobaltfilms.be` pour accepter des jobs.

## 1. Créer un jeton d'enregistrement

Sur Gitea : **AlphaNote → Réglages → Actions → Runners → Créer un nouveau runner**
(portée dépôt). Copier le **registration token** (valable un temps limité).

## 2. Installer le runner

Télécharger le binaire `act_runner` (série 3.x) depuis
<https://gitea.com/gitea/runner/releases> (artefact `macOS`/`darwin`), puis :

```bash
chmod +x act_runner
# optionnel : le mettre dans /usr/local/bin
```

## 3. Enregistrer le runner (label hôte macOS)

```bash
./act_runner register \
  --instance https://git.cobaltfilms.be \
  --token <REGISTRATION_TOKEN> \
  --labels macos:host \
  --name alphanote-mac
```

`macos:host` = les jobs `runs-on: macos` tournent directement sur cette machine.

## 4. Lancer le runner

```bash
./act_runner daemon
```

Pour le garder vivant au démarrage, l'enregistrer comme service launchd (ou le
lancer dans un terminal tmux permanent). On peut surcharger les labels sans
re-enregistrer : `./act_runner daemon --labels macos:host`.

## 5. Vérifier

**AlphaNote → Actions → Runners** : le runner `alphanote-mac` doit apparaître
**en ligne**. Pousser une branche : le job *Build et tests (macOS)* s'exécute
dessus, et son statut s'affiche sur la PR qui part de cette branche.

## 6. (Optionnel) Bloquer la fusion tant que la CI est rouge

**Réglages → Branches → `main` → Protection** : activer les *status checks* et
exiger le contexte de la CI avant merge. C'est ce qui fait de la CI une condition
de fusion, comme dans cockpit.

## Note sécurité

Le mode hôte exécute les jobs **sans isolation** sur le Mac, avec les droits du
compte qui lance `act_runner`. Le dépôt est public : n'importe qui peut ouvrir
une PR. D'où trois règles :

1. **Pas de code de fork** : le workflow ne se déclenche que sur `push` (et à
   la main). Ne jamais ajouter `pull_request` ni `pull_request_target` : pour
   une PR, Gitea lit le workflow dans la branche de la PR, qu'un fork peut
   modifier à volonté (une condition `if:` n'y protège de rien).
2. **Runner sans secrets** : ne pas lancer `act_runner` depuis la session qui
   signe et publie. Créer un compte macOS dédié (ex. `ci`, standard, sans
   trousseau de signature) ou une autre machine : pas d'identité Developer ID,
   pas de profil `notarytool`, pas de `gh` connecté, pas de clé SSH de push,
   pas de `~/.alphanote` (clés Android). Une PR qui passerait quand même ne
   trouverait rien à voler.
3. Côté Gitea, protéger `main` (pas de push direct sans revue) et activer la
   2FA des comptes qui peuvent écrire : tout push dans le dépôt lance la CI.

`Package.resolved` est versionné : la CI et les releases construisent les
mêmes versions de GRDB et swift-collections ; une mise à jour de dépendance est
un commit visible (`swift package update` puis revue du diff).
