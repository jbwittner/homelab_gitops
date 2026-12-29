# Shepod (appli maison)

Harness d'agents de code ([jbwittner/shepod](https://github.com/jbwittner/shepod), public) : un **core** (API, front, WebSocket des agents), sa base PostgreSQL par CloudNativePG, et un **agent en pod**, `tyr` (`<n>` dans les noms ci-dessous : dossier `agent-tyr`, pod `shepod-agent-tyr-0`), qui tourne avec Codex et un compte ChatGPT. Un seul env, namespace `shepod`, `shepod.app.yaml` + `manifests/` (un dossier `core/`, un dossier par agent). Référence amont : [installation](https://github.com/jbwittner/shepod/blob/main/docs/installation.md), [configuration](https://github.com/jbwittner/shepod/blob/main/docs/configuration.md).

Le dossier [agent-mimiron](../clusters/bleu-kalecgos/shepod/manifests/agent-mimiron/) contient la VM KubeVirt de [Mimiron](mimiron.md). Il partage le namespace et le core de Tyr et possède son propre profil et sa GitHub App. Les procédures StatefulSet concernent les agents en pod.

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/shepod/shepod.app.yaml` | `shepod-kalecgos`, namespace `shepod` (images publiques : pas de `ghcr-pull`) |
| `clusters/bleu-kalecgos/shepod/manifests/kustomization.yaml` | namespace `shepod`, `agents.service.yaml`, et un dossier par partie : `core/`, `agent-<n>/` |
| `clusters/bleu-kalecgos/shepod/manifests/agents.service.yaml` | `shepod-agents`, headless, 8082 (`/livez`, `/readyz`, `/status`), commun aux agents |
| `clusters/bleu-kalecgos/shepod/manifests/core/config.env` | config non secrète du core (ports, dépôt des profils) → ConfigMap `shepod-core-config` |
| `clusters/bleu-kalecgos/shepod/manifests/core/externalsecret.yaml` | OpenBao → Secret `shepod-core` : `tokens` (`tyr=…,mimiron=…`, séparés par des virgules ; champ `core_token` de chaque `secret/shepod/agent-<n>`), `front-token` (champ `front_token` de `secret/shepod/core`) |
| `clusters/bleu-kalecgos/shepod/manifests/core/database.yaml` | `Cluster` CNPG `shepod-db` (1 instance, 5 Gi, sans sauvegarde) + `PodMonitor` |
| `clusters/bleu-kalecgos/shepod/manifests/core/deployment.yaml` | core, 1 réplica en `Recreate` ; `SHEPOD_DATABASE_URL` = clé `uri` du Secret CNPG `shepod-db-app` ; `SHEPOD_CORE_TOKENS` ; `SHEPOD_FRONT_TOKEN` ; racine en lecture seule |
| `clusters/bleu-kalecgos/shepod/manifests/core/service.yaml` | `shepod-core` : 8080 (front, API), 8081 (WebSocket des agents, non routé) |
| `clusters/bleu-kalecgos/shepod/manifests/core/httproute.yaml` | `shepod.lan.wittner.tech` → core 8080 |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/config.env` | config non secrète de l'agent (`SHEPOD_AGENT_NAME`, `SHEPOD_PROVIDER`, `SHEPOD_MODEL`, port, URL du core) → ConfigMap `shepod-agent-<n>-config` ; port et URL du core répétés dans chaque agent |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/externalsecret.yaml` | `secret/shepod/agent-<n>` → Secret `shepod-agent-<n>` : `core-token` (champ `core_token`) |
| `clusters/bleu-kalecgos/shepod/manifests/agent-<n>/statefulset.yaml` | StatefulSet mono-réplica, PVC 10 Gi `openebs-lvm` sur `/home/node`, `fsGroup: 1000` |
| `clusters/bleu-kalecgos/shepod/manifests/agent-tyr/github-app.yaml`, `github/` | jeton GitHub App de `tyr`, `gh` et `gitconfig` qui le lisent (« GitHub App de tyr ») |
| `clusters/bleu-kalecgos/shepod/manifests/agent-tyr/kubeconfig.externalsecret.yaml` | Secret `shepod-agent-tyr-kubeconfig` sur `/etc/shepod-kube` : kubeconfig à deux contextes (« Accès Kubernetes de tyr ») |
| `components/rbac/manifests/shepod-tyr.yaml` | compte `shepod-agent-tyr`, son jeton et ses droits, identiques sur les deux clusters |
| `clusters/bleu-malygos/external-services/manifests/shepod.yaml` | relais de `shepod.lan.wittner.tech` vers kalecgos |
| `script/shepod-update.sh` | passe core, agents et sous-images au dernier tag utilisable, puis commite |

## Contraintes

| Point | |
|---|---|
| Exposition | LAN seulement : une page de connexion à jeton unique (`SHEPOD_FRONT_TOKEN`), pas de comptes ; pas de forward-auth sur la Gateway Cilium |
| Connexion | cookie de session `Secure` (HTTPS obligatoire, fourni par la Gateway), valable 30 jours, signé avec le jeton : changer `front_token` déconnecte tout le monde |
| Un core | registre des agents en mémoire : `replicas: 1`, `Recreate` (jamais deux cores face aux mêmes agents) |
| Une instance par agent | Le core refuse une seconde instance du même agent. Un StatefulSet à un réplica pour Tyr, une VM pour Mimiron |
| Disque des agents | `/home/node` (worktrees, sessions), jetable : pas de Velero. PVC neuf = vide (l'image n'y met rien). Celui de `tyr` porte sa connexion ChatGPT : ni copie ni restauration |
| sudo | contrat de l'image agent : pas de `allowPrivilegeEscalation: false` ; PodSecurity `baseline` |
| Versions | core et agents au **même tag** : le core n'accepte que la version de contrat courante ou précédente |
| Config des pods | non secrète dans `config.env` de chaque dossier (ConfigMaps suffixées d'un hash : une modif relance les pods) ; secrets en `secretKeyRef` dans les manifestes |
| Secrets | lus au démarrage puis retirés de l'environnement : un changement demande un redémarrage |

## Secrets (OpenBao)

Un secret par partie, comme les dossiers de `manifests/` :

| Secret | Champ | Lu par |
|---|---|---|
| `secret/shepod/core` | `front_token` : jeton à coller sur la page de connexion | core |
| `secret/shepod/agent-<n>` | `core_token` : jeton de l'agent auprès du core | l'agent et le core |
| `secret/shepod/agent-tyr` | `github_app_private_key` : clé privée de sa GitHub App | ESO seulement |
| `secret/shepod/agent-tyr` | `kalecgos_token`, `kalecgos_ca`, `malygos_token`, `malygos_ca` : accès Kubernetes | l'agent, dans son kubeconfig |

Jetons hexadécimaux (sans virgule ni espace : ce sont les séparateurs de `SHEPOD_CORE_TOKENS`) :

```sh
export BAO_ADDR=https://openbao.lan.wittner.tech
bao login -method=oidc
bao kv put secret/shepod/core front_token="$(openssl rand -hex 32)"
bao kv put secret/shepod/agent-tyr core_token="$(openssl rand -hex 32)"
```

`put` remplace tout le secret : pour changer un champ sans toucher aux autres, `bao kv patch`. Lire le jeton pour se connecter : `bao kv get -field=front_token secret/shepod/core`.

Sans ces champs, les Secrets `shepod-core` et `shepod-agent-<n>` manquent et les pods restent en `CreateContainerConfigError`.

Après un changement de jeton (ESO resynchronise dans l'heure) :

```sh
kubectl --context bleu-kalecgos -n shepod rollout restart deployment/shepod-core statefulset/shepod-agent-tyr
```

## Profils et skills

Dépôt [jbwittner/shepod-profiles](https://github.com/jbwittner/shepod-profiles) (public, donc sans `SHEPOD_CONFIG_REPOSITORY_TOKEN`), branche `main`, relu chaque minute par le core : un changement s'applique au message suivant, sans redémarrage. Format : [profiles.md](https://github.com/jbwittner/shepod/blob/main/docs/profiles.md).

- Version 2 du format : fournisseur et modèle ne sont plus dans `profile.yaml`, mais dans `agent-<n>/config.env` (`SHEPOD_PROVIDER`, `SHEPOD_MODEL`).
- `shepod.yaml` doit lister **chaque** agent sous son nom, celui de `SHEPOD_AGENT_NAME` (`tyr`) : un agent absent ne prend aucun message.
- Qui peut pousser sur `main` contrôle les agents : aucun accès en écriture pour eux, aucun secret dedans.
- Version lue et erreurs : page « Configuration » de Shepod.

## Agent Codex

`tyr` : `SHEPOD_PROVIDER=codex`, aucun jeton Claude (il ne serait pas prêt), `terminationGracePeriodSeconds: 110`. Son profil n'a ni `SOUL.md`, ni skill, ni sub-agent, ni `maxTurns`, ni `read-only` : Shepod ne les applique pas encore à Codex et refuserait ses messages.

Connexion ChatGPT, à faire une fois (autoriser d'abord la connexion par code dans les réglages de sécurité de ChatGPT) ; le pod tourne sans être prêt, puis le devient en moins d'une minute :

```sh
kubectl --context bleu-kalecgos -n shepod exec -it shepod-agent-tyr-0 -- codex login --device-auth
```

Ne jamais y copier un `auth.json` : une connexion par agent, renouvelée par Codex lui-même. Changer de compte : [installation](https://github.com/jbwittner/shepod/blob/main/docs/installation.md#change-its-account).

## GitHub App de tyr

`tyr` ouvre des PR sur `homelab_gitops` au nom du bot de sa GitHub App. ESO garde la clé privée et génère un jeton d'installation (1 h, renouvelé toutes les 30 min), monté sur `/run/secrets/github/token` ; `gh` et `git` le relisent à chaque appel.

| Point | |
|---|---|
| Droits | Contents RW, Pull requests RW, Metadata RO |
| Dépôts | `homelab_gitops` seulement (« Only select repositories ») ; **jamais** `shepod-profiles` : pousser sur son `main` contrôle les agents |
| `main` | **protégée** sur `homelab_gitops`, sans contournement pour l'App : un push y vaut déploiement, et toute commande de l'agent peut lire le jeton |
| Identifiants | App ID et installation ID dans `github-app.yaml` ; slug et ID du bot dans `github/gitconfig` |

ID du bot : `curl -s 'https://api.github.com/users/<slug>%5Bbot%5D' | jq .id`. Clé privée (`patch` : garde `core_token`) :

```sh
bao kv patch secret/shepod/agent-tyr github_app_private_key=@chemin/vers/cle.private-key.pem >/dev/null
```

Vérifier :

```sh
kubectl --context bleu-kalecgos -n shepod get externalsecret
kubectl --context bleu-kalecgos -n shepod exec shepod-agent-tyr-0 -- gh api installation/repositories --jq '.repositories[].full_name'
```

## Accès Kubernetes de tyr

Compte `system:serviceaccount:shepod:shepod-agent-tyr`, mêmes manifestes sur les deux clusters, ClusterRole `view` (ressources namespacées, logs des pods) et `shepod-agent-tyr-read` (nœuds, PV, StorageClass, CRD, volumes LVM, CDI, Applications ArgoCD) ; ni Secrets, ni exec, ni écriture. Pas de `kubectl top` (metrics-server absent) : RAM réservée par `kubectl describe node`. Changer ses droits : `components/rbac/manifests/shepod-tyr.yaml`.

| Contexte | Serveur | Jeton (longue durée) |
|---|---|---|
| `bleu-kalecgos` (défaut) | `https://kubernetes.default.svc` | `kalecgos_token` |
| `bleu-malygos` | `https://192.168.1.15:6443` | `malygos_token` |

`kubectl` et `helm` viennent de l'image de tyr, `shepod-agent-tyr` (« Mise à jour ») ; `shepod-agent` ne les a pas.

Copier les jetons (après le sync de `rbac-kalecgos` et `rbac-malygos`, et à chaque rotation) ; rien n'est affiché :

```sh
for C in kalecgos malygos; do
  TOKEN=$(kubectl --context bleu-$C -n shepod get secret shepod-agent-tyr-token -o jsonpath='{.data.token}' | base64 -d)
  CA_DATA=$(kubectl --context bleu-$C -n shepod get secret shepod-agent-tyr-token -o jsonpath='{.data.ca\.crt}')
  bao kv patch secret/shepod/agent-tyr ${C}_token="$TOKEN" ${C}_ca="$CA_DATA" >/dev/null
done
unset TOKEN CA_DATA
kubectl --context bleu-kalecgos -n shepod annotate externalsecret shepod-agent-tyr-kubeconfig force-sync=$(date +%s) --overwrite
```

Sans le `annotate` : effet sous 1 h. Pas de redémarrage du pod. Un des quatre champs absent : pas de kubeconfig du tout, l'agent démarre sans.

Rotation : `kubectl --context bleu-<cluster> -n shepod delete secret shepod-agent-tyr-token` (révoque l'ancien ; ArgoCD le recrée), puis copier.

Vérifier (attendu : `yes` deux fois, puis `no` partout) :

```sh
C=bleu-kalecgos   # puis bleu-malygos
AS=system:serviceaccount:shepod:shepod-agent-tyr
kubectl --context $C auth can-i list pods -A --as=$AS
kubectl --context $C auth can-i list nodes --as=$AS
kubectl --context $C auth can-i get secrets -A --as=$AS
kubectl --context $C auth can-i create pods -A --as=$AS
```

## Ajouter un agent en pod

Exemple : `qa`, avec Codex comme `tyr` (sa connexion ChatGPT est à faire aussi, « Agent Codex »). Un agent Claude Code demande en plus un champ `claude_oauth_token` (sortie de `claude setup-token`) dans son secret ; modèle dans l'historique git : `agent-sre`, commit `a10c4f7`.

1. `bao kv put secret/shepod/agent-qa core_token="$(openssl rand -hex 32)"`.
2. `core/externalsecret.yaml` : clé `qa` (champ `core_token` de `shepod/agent-qa`) et entrée `,qa={{ .qa }}` dans `tokens`.
3. Copier le dossier : `cp -R clusters/bleu-kalecgos/shepod/manifests/agent-tyr clusters/bleu-kalecgos/shepod/manifests/agent-qa`, puis remplacer `tyr` par `qa` dans ses fichiers (chemin OpenBao compris) ; sans GitHub App, retirer `github-app.yaml`, `github/` et leurs volumes ; sans accès Kubernetes, `kubeconfig.externalsecret.yaml`, son volume et `KUBECONFIG` (avec : copier aussi `components/rbac/manifests/shepod-tyr.yaml`).
4. `kustomization.yaml` (racine de `manifests/`) : ajouter `agent-qa` aux `resources`.
5. `shepod-profiles` : ajouter `qa` à `shepod.yaml`.
6. Commit, puis relancer le core une fois le Secret `shepod-core` à jour : il lit la liste au démarrage seulement (`rollout restart deployment/shepod-core`).

## Retirer un agent en pod

1. Inverse des étapes 2 à 5 ci-dessus (supprimer le dossier `agent-<n>/`) ; commit : ArgoCD (`prune`) supprime StatefulSet, ConfigMap et ExternalSecret.
2. `rollout restart deployment/shepod-core` une fois `shepod-core` à jour.
3. PVC hors de l'Application, gardé : `kubectl --context bleu-kalecgos -n shepod delete pvc home-shepod-agent-<n>-0`.
4. Secret OpenBao : `bao kv metadata delete secret/shepod/agent-<n>` (définitif, toutes les versions).

## Mise à jour

Images `ghcr.io/jbwittner/shepod-core` et `shepod-agent`, tag `main-<date UTC>-<sha>` publié par la CI de Shepod à chaque commit sur `main`, épinglé à son digest.

`tyr` utilise `ghcr.io/jbwittner/shepod-agent-tyr` : `shepod-agent` plus `kubectl` et `helm`, publiée par `shepod-profiles`. Même format de tag, mais date et sha propres : la version de Shepod n'y figure pas. Le script la déduit des couches de l'image ; Renovate ne la vérifie pas : avant de merger sa PR, contrôler le `FROM` de `images/agent-tyr/Dockerfile` (`shepod-profiles`).

- **Renovate** : groupe `shepod` (core et agents dans une même PR), sans délai de 7 jours, merge manuel (`renovate.json`).
- **À la main**, depuis la racine du dépôt :

```sh
script/shepod-update.sh                                  # dernier tag utilisable
script/shepod-update.sh main-20261221170855-dae4a6d      # ce tag précis
git push                                                 # puis PR
```

Sous-images (`shepod-agent-<n>`, trouvées dans les manifestes) : le script prend leur dernier tag construit sur le tag de Shepod choisi. Sans argument, il saute les tags de Shepod sur lesquels une sous-image manque encore, et ne redescend jamais sous le core en place ; avec un tag, il s'arrête. Pour débloquer : monter le `FROM` dans `shepod-profiles`, attendre sa CI, relancer.

Le script réécrit les lignes `image:` (`tag@sha256:…`) et commite `chore(shepod): déployer <tag>` ; il ne pousse pas. Kustomize transmet la référence du core dans `mimiron.data.core-image`. Après synchronisation, [réinstaller le programme natif de Mimiron](mimiron.md#maintenance).

## Vérifier

```sh
kubectl --context bleu-kalecgos -n shepod get cluster,pods
kubectl --context bleu-kalecgos -n shepod logs deploy/shepod-core | tail
curl -s -o /dev/null -w "%{http_code}\n" https://shepod.lan.wittner.tech/api/agents   # 401 sans session : la connexion est active
```
