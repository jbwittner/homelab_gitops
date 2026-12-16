# Hermes

[Hermes Agent](https://hermes-agent.nousresearch.com/) (Nous Research) en mode **gateway** : un pod, trois services supervisés par s6 (passerelle messagerie, API OpenAI-compatible `8642`, dashboard `9119`). Sur kalecgos, namespace `hermes`. Référence amont : [user-guide/docker.md](https://github.com/NousResearch/hermes-agent/blob/main/website/docs/user-guide/docker.md) (pas le Quickstart, installation locale).

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/hermes/hermes.app.yaml` | `hermes-kalecgos` : manifestes simples |
| `clusters/bleu-kalecgos/hermes/manifests/statefulset.yaml` | 1 réplica, PVC 15 Gi `openebs-lvm` sur `/opt/data`, aucun initContainer |
| `clusters/bleu-kalecgos/hermes/manifests/config/hermes.env` | variables non secrètes (API, dashboard, OIDC) → ConfigMap `hermes-vars` |
| `clusters/bleu-kalecgos/hermes/manifests/externalsecret.yaml` | `secret/hermes` → Secret `hermes-managed`, fichier `.env` de la couche managed : secrets communs (voir « Secrets ») |
| `clusters/bleu-kalecgos/hermes/manifests/kubeconfig.externalsecret.yaml` | Secret `hermes-kubeconfig` sur `/etc/hermes-kube` : kubeconfig à deux contextes (voir « Accès Kubernetes ») |
| `clusters/bleu-kalecgos/hermes/manifests/profiles.externalsecret.yaml` | `secret/hermes` → Secret `hermes-profiles`, un `<profil>.env` par profil sur `/etc/hermes-profiles` : Discord, GitHub (voir « Secrets par profil ») |
| `clusters/bleu-kalecgos/hermes/manifests/github-app-agent-sre.externalsecret.yaml` | `secret/hermes` → Secret `github-app-agent-sre` sur `/run/secrets/github-app/agent-sre` : GitHub App de l'agent SRE (voir « GitHub App de l'agent SRE ») |
| `clusters/bleu-kalecgos/hermes/manifests/httproute.yaml` | `hermes.lan.wittner.tech` → dashboard, `hermes-api.lan.wittner.tech` → API |
| `clusters/bleu-malygos/external-services/manifests/hermes.yaml` | relais des deux hostnames vers kalecgos |
| `clusters/bleu-malygos/authelia/manifests/config/clients.yml` | client OIDC `hermes` (public, PKCE) |
| `clusters/bleu-kalecgos/velero/manifests/schedule-hermes.yaml` | Velero chaque nuit (03:00 UTC), 30 jours |
| `components/rbac/manifests/hermes.yaml` | compte `hermes` en lecture, identique sur les deux clusters (voir « Accès Kubernetes ») |
| `clusters/<cluster>/rbac/` | `rbac-kalecgos`, `rbac-malygos` ; malygos ajoute le namespace et un jeton longue durée |

## Contraintes

| Point | |
|---|---|
| Code arbitraire | l'agent exécute dans le pod du code décidé par un LLM (`terminal.backend: local`). Garde-fou : accès Kubernetes en **lecture seule**, sans Secrets ni exec (« Accès Kubernetes »). Sortie réseau **libre** ([décisions](decisions.md)) : tout ce qu'il lit peut sortir |
| Exposition | LAN seulement ; jamais de route publique (dashboards et API exposés compromis en juin 2026, doc amont) |
| Root au démarrage | voulu : s6 chown `/opt/data` puis passe en uid 10000. Pas de `runAsNonRoot`, pas de `command:` (l'ENTRYPOINT lance s6) |
| Dashboard | refuse de démarrer sans fournisseur d'auth sur un bind non-loopback ; ici OIDC Authelia |
| Messagerie | un token invalide fait sortir toute la gateway (et l'API avec). Pas de messagerie voulue = variable absente, jamais de placeholder |
| État | tout dans `/opt/data` (`config.yaml`, skills, mémoire, `auth.json`, sessions) ; seul filet : Velero. PVC neuf = vide |
| Secrets | tout `hermes-managed` est lisible par l'agent et vaut pour tous les profils ; tout `hermes-profiles` est lisible par l'agent de n'importe quel profil (même pod) : jetons aux droits restreints seulement ; idem `hermes-kubeconfig` (lecture seule) |
| PVC RWO | rollout avec coupure |

## Avant le premier sync (une fois)

```sh
export BAO_ADDR=https://openbao.lan.wittner.tech
bao login -method=oidc
bao kv put secret/hermes api_server_key="$(openssl rand -hex 32)"
```

Sans `secret/hermes`, le pod reste en `CreateContainerConfigError`. Client Authelia : public, aucun secret.

## Premier boot sur PVC neuf

Les sondes sont **commentées** dans `statefulset.yaml` le temps de l'init (sinon kubelet tue le conteneur au bout de 11 min). Pendant ce temps, `1/1 Running` ne prouve rien : se fier aux logs.

1. Profil shell (sans lui, l'outil terminal de l'agent perd `/opt/hermes/bin` du `PATH` : `/etc/profile` l'écrase). Jamais de `~/.bash_profile` ni `~/.bash_login` (bash ignorerait `.profile`).

   ```sh
   kubectl --context bleu-kalecgos -n hermes exec -i hermes-0 -c hermes -- sh -s <<'EOF'
   install -d -o 10000 -g 10000 -m 0755 /opt/data/home
   printf 'export PATH="/opt/hermes/bin:/opt/hermes/.venv/bin:$PATH"\n' > /opt/data/home/.profile
   chown 10000:10000 /opt/data/home/.profile
   EOF
   ```

2. Modèle et fournisseur dans `/opt/data/config.yaml`. Vu en v2026.9.24 : le défaut `provider: "auto"` + `base_url` fige la gateway au démarrage, sans aucun log (`openrouter` aussi). Valeur sûre : `custom` ou une vraie clé (`openai-codex`, `anthropic`, `nous`…). Avant :

   ```yaml
   model:
     default: gpt-5.6-terra
     provider: openai-codex
     base_url: https://chatgpt.com/backend-api/codex
     api_mode: codex_responses
   ```

3. Connexion au fournisseur LLM : flux device code à la main (écrit `/opt/data/auth.json`, hors Git).
4. Secrets d'agent (Discord, GitHub) : bloc `secrets` et `terminal.env_passthrough` dans le `config.yaml` de chaque profil (« Secrets par profil », étape 2) ; sans lui, aucun, sans erreur.
5. Relancer la gateway sans redémarrer le pod, puis vérifier les deux ports :

   ```sh
   kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- /package/admin/s6/command/s6-svc -r /run/service/gateway-default
   kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
     'for p in 8642 9119; do printf "%s -> " $p; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:$p/; done'
   # attendu : 8642 -> 404, 9119 -> 302
   ```

6. Décommenter les sondes, commit, push.

`kubectl exec` entre en **root** : tout fichier créé à la main → `chown 10000:10000`, sinon `Permission denied` côté Hermes.

Reprendre l'ancien état : dépôt `jbwittner/homelab_hermes` (figé au 2026-10-22), copie manuelle de ce qu'on veut garder (`config.yaml`, `SOUL.md`, `skills/`), puis `chown`.

## Accès

| | |
|---|---|
| Dashboard | <https://hermes.lan.wittner.tech>, connexion Authelia |
| API | `https://hermes-api.lan.wittner.tech/v1/…`, en-tête `Authorization: Bearer <API_SERVER_KEY>` |
| Webhooks | `POST https://hermes.lan.wittner.tech/webhooks/<route>` (profil `default`) ou `/p/<profil>/webhooks/<route>` (port `8644`, préfixe à ouvrir dans `httproute.yaml`), en-tête `X-Gitlab-Token: <WEBHOOK_SECRET>` |

Connexion qui boucle sur la page de login (cookie `Secure` non posé derrière le Gateway) : dans `/opt/data/config.yaml`, `dashboard.trusted_proxies: ["10.244.0.0/16"]` (CIDR pods de kalecgos ; Hermes refuse `0.0.0.0/0`), puis supprimer le pod.

## Alertes Alertmanager (Discord)

Alertmanager (malygos) poste les alertes dans le salon Discord par webhook. À l'ouverture d'une alerte, le texte placé hors embed (modèle `discord.contenu`, `clusters/bleu-malygos/kube-prometheus-stack/manifests/alertmanager-templates.yaml`) mentionne le bot de `sre-agent` et liste les alertes. L'agent répond dans le salon.

| Point | |
|---|---|
| Mention | `<@ID>` du bot écrit en dur dans le modèle (ID public, pas un secret). Une mention placée dans l'embed ne notifie personne, et Hermes ne lit pas les embeds : l'alerte doit être dans ce texte |
| Admission | Hermes traite un message de webhook comme un message de bot (`webhook_id`) : `DISCORD_ALLOW_BOTS=mentions` dans `sre-agent.env` (`profiles.externalsecret.yaml`). Défaut `none` : message ignoré, sans log. `DISCORD_ALLOWED_USERS` ne s'applique pas aux bots |
| Résolution | texte vide, aucune mention : l'agent n'est pas relancé |
| Répétition | nouvelle mention, donc nouvelle réponse dans le salon : toutes les 12 h (`repeat_interval`) tant que l'alerte dure, et à chaque alerte ajoutée au groupe |
| Risque | labels et annotations arrivent dans le prompt : injection possible. Tout webhook ou bot du serveur qui mentionne le bot pilote l'agent, ce qui inclut quiconque a l'URL du webhook Discord |

Nouveau bot : son ID se récupère dans Discord (mode développeur, clic droit sur le bot → Copier l'identifiant) et remplace l'ancien dans le modèle.

Mise en place (une fois) : push, sync, force-sync de `hermes-profiles` puis suppression du pod (« Changer un secret ») ; Hermes ne lit `DISCORD_ALLOW_BOTS` qu'au démarrage. Vérifier :

```sh
kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- grep -c "^DISCORD_ALLOW_BOTS=mentions" /etc/hermes-profiles/sre-agent.env
# attendu : 1
```

Bout en bout : l'alerte factice de [supervision](supervision.md), puis une réponse de l'agent dans le salon.

Ancien webhook direct (JSON brut sur `/p/sre-agent/webhooks/alertmanager`), à retirer une fois, hors Git :

1. La route `alertmanager` sous `platforms.webhook.extra.routes` dans `/opt/data/config.yaml`, puis supprimer le pod.
2. Le champ `hermes_webhook_token` de `secret/alertmanager` (UI OpenBao). `webhook_secret` de `secret/hermes` reste : secret par défaut des routes webhook.

## Accès Kubernetes (lecture)

Compte `system:serviceaccount:hermes:hermes`, mêmes manifestes sur les deux clusters.

| Droit | |
|---|---|
| `view` (ClusterRole intégrée) | ressources namespacées, **logs des pods** compris ; ni Secrets, ni exec/attach/port-forward |
| `hermes-read` | nœuds, PV, StorageClasses, CRDs, RBAC, webhooks ; CRDs Cilium, Gateway API, cert-manager, External Secrets, CNPG, Velero (sans `downloadrequests`), OpenEBS, Prometheus, ArgoCD |
| Aucune écriture | ni `create`, ni `patch`, ni `delete` |

Dans le pod : `KUBECONFIG=/etc/hermes-kube/config` (`hermes.env`), Secret `hermes-kubeconfig` (`kubeconfig.externalsecret.yaml`).

| Contexte | Serveur | Jeton |
|---|---|---|
| `bleu-kalecgos` (défaut) | `https://kubernetes.default.svc` | celui du pod (`tokenFile`), projeté, renouvelé seul ; rien dans OpenBao |
| `bleu-malygos` | `https://192.168.1.15:6443` | Secret `hermes/hermes-token` de malygos (longue durée), copié à la main dans `secret/hermes` (`malygos_token`, `malygos_ca`) |

Champ malygos absent d'OpenBao : `hermes-kubeconfig` n'est pas créé, Hermes démarre sans kubeconfig.

`KUBECONFIG` passe dans le terminal, pas dans `execute_code` (liste de préfixes sûrs) : pour un client Python Kubernetes, ajouter `KUBECONFIG` à `terminal.env_passthrough` du `config.yaml` du profil.

Copier le jeton malygos (après le sync de `rbac-malygos`, et à chaque rotation) ; rien n'est affiché :

```sh
TOKEN=$(kubectl --context bleu-malygos -n hermes get secret hermes-token -o jsonpath='{.data.token}' | base64 -d)
CA_DATA=$(kubectl --context bleu-malygos -n hermes get secret hermes-token -o jsonpath='{.data.ca\.crt}')
bao kv patch secret/hermes malygos_token="$TOKEN" malygos_ca="$CA_DATA" >/dev/null
unset TOKEN CA_DATA
kubectl --context bleu-kalecgos -n hermes annotate externalsecret hermes-kubeconfig force-sync=$(date +%s) --overwrite
```

Sans le `annotate` : effet sous 1 h. Pas de redémarrage du pod (dossier monté, pas `subPath`).

Rotation : `kubectl --context bleu-malygos -n hermes delete secret hermes-token` (révoque l'ancien ; ArgoCD le recrée), puis copier.

Vérifier (attendu : `yes`, `yes`, puis `no` partout) :

```sh
C=bleu-kalecgos   # puis bleu-malygos
AS=system:serviceaccount:hermes:hermes
kubectl --context $C auth can-i list pods -A --as=$AS
kubectl --context $C auth can-i list nodes --as=$AS
kubectl --context $C auth can-i get secrets -A --as=$AS
kubectl --context $C auth can-i get nodes --subresource=proxy --as=$AS
kubectl --context $C auth can-i create pods --subresource=exec -A --as=$AS
kubectl --context $C auth can-i delete pods -A --as=$AS
```

Depuis le pod, en uid 10000 comme l'agent (attendu : `SecretSynced`, puis `system:serviceaccount:hermes:hermes` deux fois) :

```sh
kubectl --context bleu-kalecgos -n hermes get externalsecret hermes-kubeconfig
kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- setpriv --reuid 10000 --regid 10000 --init-groups env HOME=/opt/data sh -c \
  'for c in bleu-kalecgos bleu-malygos; do /opt/data/.local/bin/kubectl --context $c auth whoami | grep Username; done'
```

Par l'agent lui-même (Discord, `sre-agent`) : `kubectl --context bleu-malygos auth whoami` et `kubectl --context bleu-kalecgos get nodes`.

## Secrets

Hermes charge `/opt/data/.env` **par-dessus** l'environnement du pod, et le dashboard y écrit les secrets qu'on saisit (ex. Messaging → Webhook) : un secret passé en variable d'environnement peut être masqué sans que rien ne le montre. Deux étages, aucun secret en `envFrom` :

| Étage | Pour quoi | Fichier | Priorité |
|---|---|---|---|
| Couche **managed** (doc amont *user-guide/managed-scope*) | secrets **communs**, lus par les listeners du processus partagé | `externalsecret.yaml` → `/etc/hermes-managed/.env` (`HERMES_MANAGED_DIR`, dans `hermes.env`) | bat tout, dans **chaque** profil : `.env` du PVC, environnement, secrets par profil ; le dashboard et `hermes config set` refusent de l'écrire |
| **Par profil** (source `command`, doc amont *user-guide/secrets/command*) | secrets d'un agent | `profiles.externalsecret.yaml` → `/etc/hermes-profiles/<profil>.env` | bat le `.env` du profil (`override_existing`), pas le managed |

Choix de l'étage : selon **qui lit** le secret. Un listener (API, webhooks : un seul pour tous les profils) → managed. Un agent (outil, messagerie) → par profil. Jamais une clé aux deux étages : la managed gagne partout.

| Secret | Étage | Champ de `secret/hermes` | Pourquoi |
|---|---|---|---|
| `API_SERVER_KEY` | managed + variable du conteneur | `api_server_key` | clé du listener API (profil `default`). Variable : sans elle, le script de démarrage de l'image (`docker/stage2-hook.sh`) en génère une dans `/opt/data/.env` ; managed : cette clé-là ne reprend jamais la main. Coût : un profil nommé n'a pas sa propre clé, `/p/<profil>/v1` reste fermé (amont : une clé par profil) |
| `WEBHOOK_SECRET` | managed | `webhook_secret` | secret par défaut de toutes les routes webhook ; une route sans secret fait refuser le démarrage à l'adaptateur |
| `DISCORD_BOT_TOKEN` | par profil | `discord_token_<profil>` | un bot par profil |
| `HERMES_GITHUB_TOKEN` | par profil | `github_token_<profil>` | un PAT par profil, aux droits du profil |

| Règle | |
|---|---|
| Valeurs | sans espace, `$`, `#` ni guillemet (jetons alphanumériques) |
| Nouveau secret commun | champ dans `secret/hermes`, ligne `<NOM>={{ .champ }}` dans le `.env` de `externalsecret.yaml` et entrée `data` ; push, puis « Changer un secret » |
| Nouveau secret d'agent | « Secrets par profil » |
| Isolation | **logique** seulement : profils dans le même processus, même uid 10000. L'agent de n'importe quel profil peut lire `/etc/hermes-managed`, `/etc/hermes-profiles` et les `.env` des autres profils dans le PVC ; le jeton du ServiceAccount `hermes` est commun. Des PAT séparés limitent les droits, pas l'identité (tous agissent en ton nom). Isolation réelle : un pod par profil |

Contrôle : clés pinées vues par Hermes, aucune redéfinie dans le PVC (noms seulement) :

```sh
kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
  '/opt/hermes/bin/hermes config show | grep -A1 "managed by"; echo "-- doublons PVC :"; grep -oE "^[A-Z_]+=" /etc/hermes-managed/.env | sed "s/^/^/" | grep -f - /opt/data/.env | cut -d= -f1'
# attendu : « Managed env keys: API_SERVER_KEY, WEBHOOK_SECRET », rien après « doublons PVC : »
```

## Changer un secret

Hermes ne lit ses secrets qu'au démarrage : redémarrer le pod. Saisie masquée, rien dans l'historique :

```sh
read -rs "V?Valeur : "
bao kv patch secret/hermes <champ>="$V"
unset V
kubectl --context bleu-kalecgos -n hermes annotate externalsecret hermes-managed force-sync=$(date +%s) --overwrite    # secret commun
kubectl --context bleu-kalecgos -n hermes annotate externalsecret hermes-profiles force-sync=$(date +%s) --overwrite   # secret par profil
kubectl --context bleu-kalecgos -n hermes delete pod hermes-0
```

## Secrets par profil

Chaque profil charge son propre fichier par la source de secrets **command** d'Hermes, réglée dans **son** `config.yaml` (un profil nommé n'hérite pas du bloc `secrets:` de la racine). Rien n'est écrit dans les `.env` d'Hermes : les valeurs d'OpenBao l'emportent, au démarrage, pour les seules clés qu'elles définissent.

| Règle | |
|---|---|
| Où | Secret `hermes-profiles`, monté en lecture seule sur `/etc/hermes-profiles` ; `optional` : un champ absent d'OpenBao bloque tout le Secret (Discord et GitHub de **tous** les profils), pas Hermes |
| Chargement | au démarrage, après le `.env` du profil ; `override_existing: true` : bat une valeur saisie dans le dashboard ou restée dans le `.env` du profil |
| Profil sans un secret | pas de ligne dans son `<profil>.env`, jamais vide ni factice |
| Nouveau profil | champs `<secret>_<profil>` (tirets → `_`), clé `<profil>.env` dans le template et entrées `data`, puis les étapes ci-dessous |

| Profil | `config.yaml` | Discord | GitHub : PAT fine-grained, dépôts choisis, 90 j |
|---|---|---|---|
| `default` | `/opt/data/config.yaml` | **désactivé pour le moment** (commenté dans `profiles.externalsecret.yaml`) : ni Discord ni GitHub ; prévu `discord_token_default` | prévu `github_token_default` : Issues RW, Pull requests RW, Contents RO, Metadata RO, Projects RW (sinon PAT classic `repo` + `project`) |
| `sre-agent` | `/opt/data/profiles/sre-agent/config.yaml` | `discord_token_sre_agent`, `discord_allowed_users_sre_agent` ; `DISCORD_ALLOW_BOTS=mentions` en dur (« Alertes Alertmanager ») | `github_token_sre_agent` : Issues RW, Contents RO, Metadata RO |

Discord : une application bot distincte par profil (un même token sur deux profils connecte le même bot deux fois, ou empêche le multiplexage tant que `gateway.multiplex_profiles` n'est pas posé). Portail développeur, Bot → Privileged Gateway Intents : **Message Content Intent** obligatoire (sinon `PrivilegedIntentsRequired`, `✗ discord failed to connect`) ; Server Members Intent seulement pour des noms d'utilisateur ou `DISCORD_ALLOWED_ROLES`. `DISCORD_ALLOWED_USERS` : ID numériques séparés par des virgules, sans espace ; sans lui, le bot se connecte puis **refuse tout message** (« No Discord access policy configured »). `DISCORD_HOME_CHANNEL` : comme le token (champ + ligne) ; jamais `DISCORD_ALLOW_ALL_USERS`.

GitHub : `HERMES_GITHUB_TOKEN`, pas `GITHUB_TOKEN`/`GH_TOKEN` (Hermes les retire du terminal, même en passthrough). Le terminal et `execute_code` ne le voient que si le `config.yaml` du profil le déclare (`terminal.env_passthrough`) ; Hermes le passe avec la valeur du profil qui exécute, jamais celle d'un autre. Un PAT agit en ton nom : pas d'approbation de tes propres PR.

1. Les jetons dans OpenBao, **avant** le push (saisie masquée, rien d'affiché) :

   ```sh
   read -rs "V?Token bot Discord sre-agent : "
   bao kv patch secret/hermes discord_token_sre_agent="$V"
   read -rs "V?PAT GitHub sre-agent : "
   bao kv patch secret/hermes github_token_sre_agent="$V"
   unset V
   read -r "U?ID(s) Discord autorises pour sre-agent : "
   bao kv patch secret/hermes discord_allowed_users_sre_agent="$U"
   unset U
   ```

2. Une fois par PVC et par profil, dans son `config.yaml` (hors Git, `chown 10000:10000` si créé en root ; `terminal:` existe déjà, y ajouter la clé). Sans ce bloc, le profil n'a ni Discord ni GitHub, sans erreur visible. Possible avant le push : fichier absent = un log d'échec, Hermes démarre.

   ```yaml
   secrets:
     command:
       enabled: true
       command: cat /etc/hermes-profiles/<profil>.env
       override_existing: true
   terminal:
     env_passthrough: [HERMES_GITHUB_TOKEN]   # profil avec GitHub seulement
   ```

3. Push, sync (un nouveau volume relance déjà le pod, parfois avant que le Secret existe), puis, une fois `hermes-profiles` en `SecretSynced`, supprimer le pod (Hermes ne lit les sources qu'au démarrage).
4. Vérifier (noms seulement) :

   ```sh
   kubectl --context bleu-kalecgos -n hermes get externalsecret hermes-managed hermes-profiles
   kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
     'cd /etc/hermes-profiles && grep -cE "^(DISCORD_BOT_TOKEN|HERMES_GITHUB_TOKEN)=" *.env'
   # attendu : sre-agent.env:2 (default désactivé pour le moment)
   kubectl --context bleu-kalecgos -n hermes logs hermes-0 -c hermes --tail 200 | grep -i discord
   ```

   Discord, token seul : une ligne « No Discord access policy configured » **par profil** = token chargé ; aucune pour `sre-agent` = son fichier n'est pas lu. Dans Discord, les deux bots apparaissent en ligne. GitHub : demander à l'agent de chaque profil `test -n "$HERMES_GITHUB_TOKEN" && echo set || echo unset` (attendu : `set`).

## GitHub App de l'agent SRE

Secret `github-app-agent-sre` (`github-app-agent-sre.externalsecret.yaml`), monté en lecture seule sur `/run/secrets/github-app/agent-sre`, un fichier par clé. Hors `.env` : la clé privée est multiligne.

| Fichier | Champ de `secret/hermes` | Valeur |
|---|---|---|
| `app-id` | `github_app_id_sre_agent` | identifiant de la GitHub App |
| `installation-id` | `github_app_installation_id_sre_agent` | identifiant de l'installation (tous les dépôts sur le même compte) ; fin d'URL de `github.com/settings/installations/<ID>` |
| `private-key.pem` | `github_app_private_key_sre_agent` | clé privée de l'App (PEM) |

| Règle | |
|---|---|
| Volume | `optional` : un champ absent d'OpenBao laisse le dossier vide, Hermes démarre |
| Rotation | dossier monté, pas `subPath` : nouvelle valeur visible sans redémarrage (sous 1 h, ou `force-sync`) |
| Isolation | lisible par l'agent de **n'importe quel** profil (même pod, même uid) : installation sur les seuls dépôts utiles, droits minimaux |

Saisie (avant le push ; rien d'affiché, `@` lit la clé depuis le fichier téléchargé) :

```sh
read -r "V?App ID : "
bao kv patch secret/hermes github_app_id_sre_agent="$V"
read -r "V?Installation ID : "
bao kv patch secret/hermes github_app_installation_id_sre_agent="$V"
unset V
bao kv patch secret/hermes github_app_private_key_sre_agent=@chemin/vers/cle.private-key.pem >/dev/null
rm chemin/vers/cle.private-key.pem
kubectl --context bleu-kalecgos -n hermes annotate externalsecret github-app-agent-sre force-sync=$(date +%s) --overwrite
```

Vérifier (noms seulement ; attendu : `SecretSynced`, puis `app-id installation-id private-key.pem`) :

```sh
kubectl --context bleu-kalecgos -n hermes get externalsecret github-app-agent-sre
kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- ls /run/secrets/github-app/agent-sre
```

## Migration : GitHub hors de la couche managed (une fois)

Avant : `HERMES_GITHUB_TOKEN` managed, un PAT pour tous les profils, aucune config dans le PVC. Après la bascule, un profil sans `secrets.command` perd GitHub sans erreur, et un `HERMES_GITHUB_TOKEN` resté dans un `.env` du PVC (masqué jusque-là) ressort.

1. Créer le PAT de `sre-agent` (droits ci-dessus ; `default` désactivé pour le moment, donc sans GitHub), puis « Secrets par profil », étape 1.
2. Chercher un `HERMES_GITHUB_TOKEN` resté dans les `.env` d'Hermes (noms de fichiers seulement) :

   ```sh
   kubectl --context bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
     'grep -l "^HERMES_GITHUB_TOKEN=" /opt/data/.env /opt/data/profiles/*/.env 2>/dev/null; true'
   # attendu : rien ; sinon retirer la ligne à la main
   ```

3. « Secrets par profil », étape 2, dans le `config.yaml` de `sre-agent`.
4. Push, `SecretSynced` sur `hermes-managed` et `hermes-profiles`, supprimer le pod, puis vérifier : « Secrets par profil », étape 4 ; « Contrôle » de « Secrets » (plus de `HERMES_GITHUB_TOKEN` managed).
5. Révoquer l'ancien PAT partagé sur GitHub, puis retirer le champ `github_token` de `secret/hermes` (UI OpenBao).

## Mémoire (holographic)

SQLite local, aucune clé ni service externe. Une fois par PVC :

```sh
kubectl --context bleu-kalecgos -n hermes exec -i hermes-0 -c hermes -- sh -s <<'EOF'
export PATH="/opt/hermes/bin:/opt/hermes/.venv/bin:$PATH"
hermes config set memory.provider holographic
chown 10000:10000 /opt/data/config.yaml
EOF
kubectl --context bleu-kalecgos -n hermes delete pod hermes-0
```

| Point | |
|---|---|
| Base | `/opt/data/memory_store.db` ; un `db_path` en `~` dans le `config.yaml` racine est hérité par tous les profils (une base partagée) |
| NumPy | absent de l'image en v2026.9.24 : `probe`, `reason`, `contradict` inertes (repli sur la recherche FTS) |
| Inspection | jamais ouvrir la base en root (un `-wal`/`-shm` root bloque la gateway) ; pas de `sqlite3` dans l'image |

## Agrandir le PVC

`volumeClaimTemplates` immuable et sans effet sur le PVC existant : deux opérations.

```sh
kubectl --context bleu-kalecgos -n hermes delete statefulset hermes --cascade=orphan   # après le commit ; ArgoCD le recrée
kubectl --context bleu-kalecgos -n hermes patch pvc data-hermes-0 -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
kubectl --context bleu-kalecgos -n hermes get pvc data-hermes-0 -w                      # FileSystemResizePending se résout seul
```

## Repartir de zéro

Tout est perdu (pour récupérer : restauration Velero, [sauvegardes](sauvegardes.md)). `kubectl scale` est annulé par ArgoCD : `replicas: 0` par commit, puis :

```sh
kubectl --context bleu-kalecgos -n hermes delete pvc data-hermes-0   # irréversible
```

`replicas: 1` par commit, puis « Premier boot sur PVC neuf ».

## Vérifier

```sh
kubectl --context bleu-kalecgos -n hermes get sts,pod,pvc,externalsecret,httproute
kubectl --context bleu-kalecgos -n hermes logs hermes-0 -f
kubectl --context bleu-kalecgos -n velero get schedule hermes
```
