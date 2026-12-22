# Shepod (appli maison)

Harness d'agents de code ([jbwittner/shepod](https://github.com/jbwittner/shepod), public) : un **core** (API, front, WebSocket des agents), sa base PostgreSQL par CloudNativePG, et deux **agents** (`agent-product-owner`, `agent-sre` ; `<n>` = `product-owner` ou `sre` dans les noms ci-dessous). Un seul env, namespace `shepod`, composant à plat (`shepod.app.yaml` + `manifests/`). Référence amont : [installation](https://github.com/jbwittner/shepod/blob/main/docs/installation.md), [configuration](https://github.com/jbwittner/shepod/blob/main/docs/configuration.md).

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/shepod/shepod.app.yaml` | `shepod-kalecgos`, namespace `shepod` (images publiques : pas de `ghcr-pull`) |
| `clusters/bleu-kalecgos/shepod/manifests/config/core.env` | config non secrète du core (ports, dépôt des profils) → ConfigMap `shepod-core-config` |
| `clusters/bleu-kalecgos/shepod/manifests/config/agent-<n>.env` | config non secrète d'un agent (`SHEPOD_AGENT_NAME`, port, URL du core) → ConfigMap `shepod-agent-<n>-config` ; port et URL du core répétés dans chaque fichier |
| `clusters/bleu-kalecgos/shepod/manifests/database.yaml` | `Cluster` CNPG `shepod-db` (1 instance, 5 Gi, sans sauvegarde) + `PodMonitor` |
| `clusters/bleu-kalecgos/shepod/manifests/core.deployment.yaml` | core, 1 réplica en `Recreate` ; `SHEPOD_DATABASE_URL` = clé `uri` du Secret CNPG `shepod-db-app` ; `SHEPOD_CORE_TOKENS` ; `SHEPOD_FRONT_TOKEN` ; racine en lecture seule |
| `clusters/bleu-kalecgos/shepod/manifests/core.service.yaml` | `shepod-core` : 8080 (front, API), 8081 (WebSocket des agents, non routé) |
| `clusters/bleu-kalecgos/shepod/manifests/agents.statefulset.yaml` | un StatefulSet mono-réplica par agent, PVC 10 Gi `openebs-lvm` sur `/home/node`, `fsGroup: 1000` |
| `clusters/bleu-kalecgos/shepod/manifests/agents.service.yaml` | `shepod-agents`, headless, 8082 (`/livez`, `/readyz`, `/status`) |
| `clusters/bleu-kalecgos/shepod/manifests/externalsecret.yaml` | `secret/shepod` (OpenBao) : champs `agent_<n>_token` → Secret `shepod-core-tokens` (`agent-product-owner=…,agent-sre=…`) et Secrets `shepod-agent-<n>` ; champ `front_token` → Secret `shepod-front-token` ; champ `claude_oauth_token` → Secret `shepod-claude-token`, commun aux agents |
| `clusters/bleu-kalecgos/shepod/manifests/httproute.yaml` | `shepod.lan.wittner.tech` → core 8080 |
| `clusters/bleu-malygos/external-services/manifests/shepod.yaml` | relais de `shepod.lan.wittner.tech` vers kalecgos |
| `script/shepod-update.sh` | passe core et agents au dernier tag publié, puis commite |

## Contraintes

| Point | |
|---|---|
| Exposition | LAN seulement : une page de connexion à jeton unique (`SHEPOD_FRONT_TOKEN`), pas de comptes ; pas de forward-auth sur la Gateway Cilium |
| Connexion | cookie de session `Secure` (HTTPS obligatoire, fourni par la Gateway), valable 30 jours, signé avec le jeton : changer `front_token` déconnecte tout le monde |
| Un core | registre des agents en mémoire : `replicas: 1`, `Recreate` (jamais deux cores face aux mêmes agents) |
| Un pod par agent | le core refuse une seconde instance vivante du même agent : un StatefulSet par agent, jamais `replicas: 2` |
| Disque des agents | `/home/node` (worktrees, sessions), jetable : pas de Velero. PVC neuf = vide (l'image n'y met rien) |
| sudo | contrat de l'image agent : pas de `allowPrivilegeEscalation: false` ; PodSecurity `baseline` |
| Versions | core et agents au **même tag** : le core n'accepte que la version de contrat courante ou précédente |
| Config | non secrète dans `config/*.env` (ConfigMaps suffixées d'un hash : une modif relance les pods) ; secrets en `secretKeyRef` dans les manifestes |
| Secrets | lus au démarrage puis retirés de l'environnement : un changement demande un redémarrage |

## Secrets (OpenBao)

Un secret, `secret/shepod` : un jeton par agent, `front_token`, le jeton à coller sur la page de connexion, et `claude_oauth_token`, le jeton du compte Claude (sortie de `claude setup-token`), partagé par les agents, qui peuvent le lire. Les autres jetons sont hexadécimaux (sans virgule ni espace : ce sont les séparateurs de `SHEPOD_CORE_TOKENS`) :

```sh
export BAO_ADDR=https://openbao.lan.wittner.tech
bao login -method=oidc
read -rs CLAUDE_TOKEN   # coller la sortie de claude setup-token, non affichée
bao kv put secret/shepod \
  agent_product_owner_token="$(openssl rand -hex 32)" \
  agent_sre_token="$(openssl rand -hex 32)" \
  front_token="$(openssl rand -hex 32)" \
  claude_oauth_token="$CLAUDE_TOKEN"; unset CLAUDE_TOKEN
```

Sur un `secret/shepod` existant, ajouter un champ sans toucher aux autres : `bao kv patch secret/shepod front_token="$(openssl rand -hex 32)"` (`put` remplace tout le secret). Jeton Claude : `read -rs CLAUDE_TOKEN`, puis `bao kv patch secret/shepod claude_oauth_token="$CLAUDE_TOKEN"; unset CLAUDE_TOKEN`. Lire le jeton pour se connecter : `bao kv get -field=front_token secret/shepod`.

Sans ces champs, les Secrets `shepod-core-tokens`, `shepod-agent-<n>`, `shepod-front-token` et `shepod-claude-token` manquent et les pods restent en `CreateContainerConfigError`.

Après un changement de jeton (ESO resynchronise dans l'heure) :

```sh
kubectl --context bleu-kalecgos -n shepod rollout restart deployment/shepod-core statefulset/shepod-agent-product-owner statefulset/shepod-agent-sre
```

## Profils et skills

Dépôt [jbwittner/shepod-profiles](https://github.com/jbwittner/shepod-profiles) (public, donc sans `SHEPOD_CONFIG_REPOSITORY_TOKEN`), branche `main`, relu chaque minute par le core : un changement s'applique au message suivant, sans redémarrage. Format : [profiles.md](https://github.com/jbwittner/shepod/blob/main/docs/profiles.md).

- `shepod.yaml` doit lister **chaque** agent sous son nom (`agent-product-owner`, `agent-sre`) : un agent absent ne prend aucun message.
- Qui peut pousser sur `main` contrôle les agents : aucun accès en écriture pour eux, aucun secret dedans.
- Version lue et erreurs : page « Configuration » de Shepod.

## Ajouter un agent

1. `bao kv patch secret/shepod agent_dev_token="$(openssl rand -hex 32)"`.
2. `externalsecret.yaml` : champ `dev` et entrée `,agent-dev={{ .dev }}` dans `shepod-core-tokens`, plus un ExternalSecret `shepod-agent-dev`.
3. `config/agent-dev.env` : copier `agent-sre.env`, `SHEPOD_AGENT_NAME=agent-dev` ; `kustomization.yaml` : ConfigMap `shepod-agent-dev-config`.
4. `agents.statefulset.yaml` : copier un StatefulSet, renommer en `shepod-agent-dev` / `agent-dev`, ConfigMap `shepod-agent-dev-config`.
5. `shepod-profiles` : ajouter `agent-dev` à `shepod.yaml`.
6. Commit, puis relancer le core une fois le Secret `shepod-core-tokens` à jour : il lit la liste au démarrage seulement (`rollout restart deployment/shepod-core`).

## Retirer un agent

1. Inverse des étapes 2 à 5 ci-dessus ; commit : ArgoCD (`prune`) supprime StatefulSet, ConfigMap et ExternalSecret.
2. `rollout restart deployment/shepod-core` une fois `shepod-core-tokens` à jour.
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
