# Shepod (appli maison)

Harness d'agents de code ([jbwittner/shepod](https://github.com/jbwittner/shepod), public) : un **core** (API, front, WebSocket des agents), sa base PostgreSQL par CloudNativePG, et quatre **agents** (`agent-product-owner`, `agent-sre`, `agent-codex`, `agent-dev` ; `<n>` = `product-owner`, `sre`, `codex` ou `dev` dans les noms ci-dessous). `agent-codex` tourne avec Codex et un compte ChatGPT, les autres avec Claude Code. Un seul env, namespace `shepod`, `shepod.app.yaml` + `manifests/` (un dossier `core/`, un dossier par agent). Référence amont : [installation](https://github.com/jbwittner/shepod/blob/main/docs/installation.md), [configuration](https://github.com/jbwittner/shepod/blob/main/docs/configuration.md).

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/shepod/shepod.app.yaml` | `shepod-kalecgos`, namespace `shepod` (images publiques : pas de `ghcr-pull`) |
| `clusters/bleu-kalecgos/shepod/manifests/kustomization.yaml` | namespace `shepod`, `agents.service.yaml`, et un dossier par partie : `core/`, `agent-<n>/` |
| `clusters/bleu-kalecgos/shepod/manifests/agents.service.yaml` | `shepod-agents`, headless, 8082 (`/livez`, `/readyz`, `/status`), commun aux agents |
| `clusters/bleu-kalecgos/shepod/manifests/core/config.env` | config non secrète du core (ports, dépôt des profils) → ConfigMap `shepod-core-config` |
| `clusters/bleu-kalecgos/shepod/manifests/core/externalsecret.yaml` | `secret/shepod` (OpenBao) → Secret `shepod-core` : `tokens` (champs `agent_<n>_token`, `agent-product-owner=…,agent-sre=…,agent-codex=…`), `front-token` (champ `front_token`) |
| `clusters/bleu-kalecgos/shepod/manifests/core/database.yaml` | `Cluster` CNPG `shepod-db` (1 instance, 5 Gi, sans sauvegarde) + `PodMonitor` |
| `clusters/bleu-kalecgos/shepod/manifests/core/deployment.yaml` | core, 1 réplica en `Recreate` ; `SHEPOD_DATABASE_URL` = clé `uri` du Secret CNPG `shepod-db-app` ; `SHEPOD_CORE_TOKENS` ; `SHEPOD_FRONT_TOKEN` ; racine en lecture seule |
| `clusters/bleu-kalecgos/shepod/manifests/core/service.yaml` | `shepod-core` : 8080 (front, API), 8081 (WebSocket des agents, non routé) |
| `clusters/bleu-kalecgos/shepod/manifests/core/httproute.yaml` | `shepod.lan.wittner.tech` → core 8080 |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/config.env` | config non secrète de l'agent (`SHEPOD_AGENT_NAME`, `SHEPOD_PROVIDER`, `SHEPOD_MODEL`, port, URL du core) → ConfigMap `shepod-agent-<n>-config` ; port et URL du core répétés dans chaque agent |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/externalsecret.yaml` | `secret/shepod` → Secret `shepod-agent-<n>` : `core-token` (champ `agent_<n>_token`), `claude-token` (champ `claude_oauth_token`, le même pour tous les agents Claude ; absent de `agent-codex`) |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/statefulset.yaml` | StatefulSet mono-réplica, PVC 10 Gi `openebs-lvm` sur `/home/node`, `fsGroup: 1000` |
| `clusters/bleu-kalecgos/shepod/manifests/agent-dev/github-app.yaml`, `github/` | jeton GitHub App de `agent-dev`, `gh` et `gitconfig` qui le lisent (« GitHub App de agent-dev ») |
| `clusters/bleu-malygos/external-services/manifests/shepod.yaml` | relais de `shepod.lan.wittner.tech` vers kalecgos |
| `script/shepod-update.sh` | passe core et agents au dernier tag publié, puis commite |

## Contraintes

| Point | |
|---|---|
| Exposition | LAN seulement : une page de connexion à jeton unique (`SHEPOD_FRONT_TOKEN`), pas de comptes ; pas de forward-auth sur la Gateway Cilium |
| Connexion | cookie de session `Secure` (HTTPS obligatoire, fourni par la Gateway), valable 30 jours, signé avec le jeton : changer `front_token` déconnecte tout le monde |
| Un core | registre des agents en mémoire : `replicas: 1`, `Recreate` (jamais deux cores face aux mêmes agents) |
| Un pod par agent | le core refuse une seconde instance vivante du même agent : un StatefulSet par agent, jamais `replicas: 2` |
| Disque des agents | `/home/node` (worktrees, sessions), jetable : pas de Velero. PVC neuf = vide (l'image n'y met rien). Celui de `agent-codex` porte sa connexion ChatGPT : ni copie ni restauration |
| sudo | contrat de l'image agent : pas de `allowPrivilegeEscalation: false` ; PodSecurity `baseline` |
| Versions | core et agents au **même tag** : le core n'accepte que la version de contrat courante ou précédente |
| Config | non secrète dans `config.env` de chaque dossier (ConfigMaps suffixées d'un hash : une modif relance les pods) ; secrets en `secretKeyRef` dans les manifestes |
| Secrets | lus au démarrage puis retirés de l'environnement : un changement demande un redémarrage |

## Secrets (OpenBao)

Un secret, `secret/shepod` : un jeton par agent, `front_token`, le jeton à coller sur la page de connexion, et `claude_oauth_token`, le jeton du compte Claude (sortie de `claude setup-token`), partagé par les agents Claude, qui peuvent le lire. Les autres jetons sont hexadécimaux (sans virgule ni espace : ce sont les séparateurs de `SHEPOD_CORE_TOKENS`) :

```sh
export BAO_ADDR=https://openbao.lan.wittner.tech
bao login -method=oidc
read -rs CLAUDE_TOKEN   # coller la sortie de claude setup-token, non affichée
bao kv put secret/shepod \
  agent_product_owner_token="$(openssl rand -hex 32)" \
  agent_sre_token="$(openssl rand -hex 32)" \
  agent_codex_token="$(openssl rand -hex 32)" \
  agent_dev_token="$(openssl rand -hex 32)" \
  front_token="$(openssl rand -hex 32)" \
  claude_oauth_token="$CLAUDE_TOKEN"; unset CLAUDE_TOKEN
```

Sur un `secret/shepod` existant, ajouter un champ sans toucher aux autres : `bao kv patch secret/shepod front_token="$(openssl rand -hex 32)"` (`put` remplace tout le secret). Jeton Claude : `read -rs CLAUDE_TOKEN`, puis `bao kv patch secret/shepod claude_oauth_token="$CLAUDE_TOKEN"; unset CLAUDE_TOKEN`. Lire le jeton pour se connecter : `bao kv get -field=front_token secret/shepod`.

Sans ces champs, les Secrets `shepod-core` et `shepod-agent-<n>` manquent et les pods restent en `CreateContainerConfigError`.

Après un changement de jeton (ESO resynchronise dans l'heure) :

```sh
kubectl --context bleu-kalecgos -n shepod rollout restart deployment/shepod-core statefulset/shepod-agent-product-owner statefulset/shepod-agent-sre statefulset/shepod-agent-codex statefulset/shepod-agent-dev
```

## Profils et skills

Dépôt [jbwittner/shepod-profiles](https://github.com/jbwittner/shepod-profiles) (public, donc sans `SHEPOD_CONFIG_REPOSITORY_TOKEN`), branche `main`, relu chaque minute par le core : un changement s'applique au message suivant, sans redémarrage. Format : [profiles.md](https://github.com/jbwittner/shepod/blob/main/docs/profiles.md).

- Version 2 du format : fournisseur et modèle ne sont plus dans `profile.yaml`, mais dans `agent-<n>/config.env` (`SHEPOD_PROVIDER`, `SHEPOD_MODEL`).
- `shepod.yaml` doit lister **chaque** agent sous son nom (`agent-product-owner`, `agent-sre`, `agent-codex`, `agent-dev`) : un agent absent ne prend aucun message.
- Qui peut pousser sur `main` contrôle les agents : aucun accès en écriture pour eux, aucun secret dedans.
- Version lue et erreurs : page « Configuration » de Shepod.

## Agent Codex

`agent-codex` : `SHEPOD_PROVIDER=codex`, aucun jeton Claude (il ne serait pas prêt), `terminationGracePeriodSeconds: 110`. Son profil n'a ni `SOUL.md`, ni skill, ni sub-agent, ni `maxTurns`, ni `read-only` : Shepod ne les applique pas encore à Codex et refuserait ses messages.

Connexion ChatGPT, à faire une fois (autoriser d'abord la connexion par code dans les réglages de sécurité de ChatGPT) ; le pod tourne sans être prêt, puis le devient en moins d'une minute :

```sh
kubectl --context bleu-kalecgos -n shepod exec -it shepod-agent-codex-0 -- codex login --device-auth
```

Ne jamais y copier un `auth.json` : une connexion par agent, renouvelée par Codex lui-même. Changer de compte : [installation](https://github.com/jbwittner/shepod/blob/main/docs/installation.md#change-its-account).

## GitHub App de agent-dev

`agent-dev` clone, pousse et ouvre des PR au nom du bot d'une GitHub App. ESO garde la clé privée et génère un jeton d'installation (1 h, renouvelé toutes les 30 min), monté sur `/run/secrets/github/token` ; `gh` et `git` le relisent à chaque appel.

| Point | |
|---|---|
| Droits | Contents RW, Pull requests RW, Metadata RO ; Workflows RW seulement s'il doit modifier `.github/workflows/` |
| Dépôts | ceux de l'installation (« Only select repositories ») ; **jamais** `homelab_gitops` ni `shepod-profiles` : pousser sur leur `main` contrôle les clusters ou les agents |
| Fuite | toute commande de l'agent peut lire le jeton, pas la clé : protéger `main` des dépôts accordés |
| Identifiants | App ID et installation ID dans `github-app.yaml` ; slug et ID du bot dans `github/gitconfig` |

ID du bot : `curl -s 'https://api.github.com/users/<slug>%5Bbot%5D' | jq .id`. Clé privée :

```sh
bao kv patch secret/shepod github_app_private_key_dev=@chemin/vers/cle.private-key.pem >/dev/null
```

Vérifier :

```sh
kubectl --context bleu-kalecgos -n shepod get externalsecret
kubectl --context bleu-kalecgos -n shepod exec shepod-agent-dev-0 -- gh api installation/repositories --jq '.repositories[].full_name'
```

## Ajouter un agent

Exemple : `agent-qa`.

1. `bao kv patch secret/shepod agent_qa_token="$(openssl rand -hex 32)"`.
2. `core/externalsecret.yaml` : champ `qa` (`agent_qa_token`) et entrée `,agent-qa={{ .qa }}` dans `tokens`.
3. Copier le dossier : `cp -R clusters/bleu-kalecgos/shepod/manifests/agent-sre clusters/bleu-kalecgos/shepod/manifests/agent-qa`, puis remplacer `sre` par `qa` dans ses quatre fichiers (`agent_sre_token` compris).
4. `kustomization.yaml` (racine de `manifests/`) : ajouter `agent-qa` aux `resources`.
5. `shepod-profiles` : ajouter `agent-qa` à `shepod.yaml`.
6. Commit, puis relancer le core une fois le Secret `shepod-core` à jour : il lit la liste au démarrage seulement (`rollout restart deployment/shepod-core`).

## Retirer un agent

1. Inverse des étapes 2 à 5 ci-dessus (supprimer le dossier `agent-<n>/`) ; commit : ArgoCD (`prune`) supprime StatefulSet, ConfigMap et ExternalSecret.
2. `rollout restart deployment/shepod-core` une fois `shepod-core` à jour.
3. PVC hors de l'Application, gardé : `kubectl --context bleu-kalecgos -n shepod delete pvc home-shepod-agent-<n>-0`.
4. Champ OpenBao : `bao kv patch` n'en retire pas ; le laisser, ou réécrire le secret entier par `bao kv put`.

## Mise à jour

Images `ghcr.io/jbwittner/shepod-core` et `shepod-agent`, tag `main-<date UTC>-<sha>` publié par la CI de Shepod à chaque commit sur `main`, épinglé à son digest.

- **Renovate** : groupe `shepod` (core et agents dans une même PR), sans délai de 7 jours, merge manuel (`renovate.json`).
- **À la main**, depuis la racine du dépôt :

```sh
script/shepod-update.sh                                  # dernier tag commun au core et à l'agent
script/shepod-update.sh main-20261221170855-dae4a6d      # ce tag précis
git push                                                 # puis PR
```

Le script réécrit les lignes `image:` (`tag@sha256:…`) et commite `chore(shepod): déployer <tag>` ; il ne pousse pas.

## Vérifier

```sh
kubectl --context bleu-kalecgos -n shepod get cluster,pods
kubectl --context bleu-kalecgos -n shepod logs deploy/shepod-core | tail
curl -s -o /dev/null -w "%{http_code}\n" https://shepod.lan.wittner.tech/api/agents   # 401 sans session : la connexion est active
```
