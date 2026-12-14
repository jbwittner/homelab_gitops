# Hermes

[Hermes Agent](https://hermes-agent.nousresearch.com/) (Nous Research) en mode **gateway** : un pod, trois services supervisés par s6 (passerelle messagerie, API OpenAI-compatible `8642`, dashboard `9119`). Sur kalecgos, namespace `hermes`. Référence amont : [user-guide/docker.md](https://github.com/NousResearch/hermes-agent/blob/main/website/docs/user-guide/docker.md) (pas le Quickstart, installation locale).

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/hermes/hermes.app.yaml` | `hermes-kalecgos` : manifestes simples |
| `clusters/bleu-kalecgos/hermes/manifests/statefulset.yaml` | 1 réplica, PVC 15 Gi `openebs-lvm` sur `/opt/data`, aucun initContainer |
| `clusters/bleu-kalecgos/hermes/manifests/config/hermes.env` | variables non secrètes (API, dashboard, OIDC) → ConfigMap `hermes-vars` |
| `clusters/bleu-kalecgos/hermes/manifests/externalsecret.yaml` | `secret/hermes` → Secret `hermes-managed`, fichier `.env` de la couche managed (voir « Secrets ») |
| `clusters/bleu-kalecgos/hermes/manifests/httproute.yaml` | `hermes.lan.wittner.tech` → dashboard, `hermes-api.lan.wittner.tech` → API |
| `clusters/bleu-malygos/external-services/manifests/hermes.yaml` | relais des deux hostnames vers kalecgos |
| `clusters/bleu-malygos/authelia/manifests/config/clients.yml` | client OIDC `hermes` (public, PKCE) |
| `clusters/bleu-kalecgos/velero/manifests/schedule-hermes.yaml` | Velero chaque nuit (03:00 UTC), 30 jours |
| `components/service-account/manifests/hermes.yaml` | compte `hermes` en lecture, identique sur les deux clusters (voir « Accès Kubernetes ») |
| `clusters/<cluster>/service-account/` | `service-account-kalecgos`, `service-account-malygos` ; malygos ajoute le namespace et un jeton longue durée |

## Contraintes

| Point | |
|---|---|
| Code arbitraire | l'agent exécute dans le pod du code décidé par un LLM (`terminal.backend: local`). Garde-fou : accès Kubernetes en **lecture seule**, sans Secrets ni exec (« Accès Kubernetes »). Sortie réseau **libre** ([décisions](decisions.md)) : tout ce qu'il lit peut sortir |
| Exposition | LAN seulement ; jamais de route publique (dashboards et API exposés compromis en juin 2026, doc amont) |
| Root au démarrage | voulu : s6 chown `/opt/data` puis passe en uid 10000. Pas de `runAsNonRoot`, pas de `command:` (l'ENTRYPOINT lance s6) |
| Dashboard | refuse de démarrer sans fournisseur d'auth sur un bind non-loopback ; ici OIDC Authelia |
| Messagerie | un token invalide fait sortir toute la gateway (et l'API avec). Pas de messagerie voulue = variable absente, jamais de placeholder |
| État | tout dans `/opt/data` (`config.yaml`, skills, mémoire, `auth.json`, sessions) ; seul filet : Velero. PVC neuf = vide |
| Secrets | tout `hermes-managed` est lisible par l'agent et vaut pour tous les profils : jetons aux droits restreints seulement |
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
   kubectl --context admin@bleu-kalecgos -n hermes exec -i hermes-0 -c hermes -- sh -s <<'EOF'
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
4. Relancer la gateway sans redémarrer le pod, puis vérifier les deux ports :

   ```sh
   kubectl --context admin@bleu-kalecgos -n hermes exec hermes-0 -c hermes -- /package/admin/s6/command/s6-svc -r /run/service/gateway-default
   kubectl --context admin@bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
     'for p in 8642 9119; do printf "%s -> " $p; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:$p/; done'
   # attendu : 8642 -> 404, 9119 -> 302
   ```

5. Décommenter les sondes, commit, push.

`kubectl exec` entre en **root** : tout fichier créé à la main → `chown 10000:10000`, sinon `Permission denied` côté Hermes.

Reprendre l'ancien état : dépôt `jbwittner/homelab_hermes` (figé au 2026-10-22), copie manuelle de ce qu'on veut garder (`config.yaml`, `SOUL.md`, `skills/`), puis `chown`.

## Accès

| | |
|---|---|
| Dashboard | <https://hermes.lan.wittner.tech>, connexion Authelia |
| API | `https://hermes-api.lan.wittner.tech/v1/…`, en-tête `Authorization: Bearer <API_SERVER_KEY>` |
| Webhooks | `POST https://hermes.lan.wittner.tech/webhooks/<route>` (profil `default`) ou `/p/<profil>/webhooks/<route>` (port `8644`, préfixe à ouvrir dans `httproute.yaml`), en-tête `X-Gitlab-Token: <WEBHOOK_SECRET>` |

Connexion qui boucle sur la page de login (cookie `Secure` non posé derrière le Gateway) : dans `/opt/data/config.yaml`, `dashboard.trusted_proxies: ["10.244.0.0/16"]` (CIDR pods de kalecgos ; Hermes refuse `0.0.0.0/0`), puis supprimer le pod.

## Webhook Alertmanager (test)

Alertmanager (malygos) poste chaque notification, en JSON brut, sur la route `alertmanager` du profil `sre-agent` (titre affiché : Agent SRE ; l'URL prend le nom du profil, pas le titre). Il ne sait pas signer en HMAC : jeton en clair (`X-Gitlab-Token`, comparaison exacte côté Hermes). Sans `prompt`, Hermes passe tout le JSON à l'agent ; `deliver: log` : réponse dans les logs seulement.

1. Le même jeton des deux côtés, **avant** le push (champ absent = ExternalSecret en erreur) :

   ```sh
   read -r "TOKEN?Jeton webhook : "
   bao kv patch secret/hermes webhook_secret="$TOKEN"
   bao kv patch secret/alertmanager hermes_webhook_token="$TOKEN"
   ```

2. Route dans `/opt/data/config.yaml` (hors Git, `chown 10000:10000` si créé en root) ; secret absent = `WEBHOOK_SECRET` :

   ```yaml
   platforms:
     webhook:
       extra:
         routes:
           alertmanager:
             profile: sre-agent   # absent = default ; l'URL /p/<profil>/ doit correspondre
             signature: gitlab
             deliver: log
   ```

3. Push, sync, puis supprimer le pod (le Secret peut arriver après le redémarrage dû au ConfigMap).
4. Vérifier : adaptateur vivant (`{"status": "ok", ...}`), puis `202` et l'appel dans les logs :

   ```sh
   kubectl --context admin@bleu-kalecgos -n hermes exec hermes-0 -c hermes -- curl -s http://127.0.0.1:8644/health
   curl -s -o /dev/null -w "%{http_code}\n" -XPOST https://hermes.lan.wittner.tech/p/sre-agent/webhooks/alertmanager \
     -H "X-Gitlab-Token: $TOKEN" -H 'Content-Type: application/json' -d '{"test":true}'
   unset TOKEN
   kubectl --context admin@bleu-kalecgos -n hermes logs hermes-0 -c hermes --tail 50
   ```

   `404` : route absente ou mauvais jeton. Bout en bout : l'alerte factice de [supervision](supervision.md) ; config prise par Alertmanager : `webhook_configs` visible dans <https://alertmanager.lan.wittner.tech/#/status>.

Chaque notification (et chaque résolution) lance l'agent, labels et annotations dans son prompt : injection possible, `deliver: log` ne limite que la sortie. Tout le LAN joint la route : quiconque a le jeton pilote l'agent. Après le test, jeton fort (`openssl rand -hex 32`, les deux champs) ou retrait.

## Accès Kubernetes (lecture)

Compte `system:serviceaccount:hermes:hermes`, mêmes manifestes sur les deux clusters.

| Droit | |
|---|---|
| `view` (ClusterRole intégrée) | ressources namespacées, **logs des pods** compris ; ni Secrets, ni exec/attach/port-forward |
| `hermes-read` | nœuds, PV, StorageClasses, CRDs, RBAC, webhooks ; CRDs Cilium, Gateway API, cert-manager, External Secrets, CNPG, Velero (sans `downloadrequests`), OpenEBS, Prometheus, ArgoCD |
| Aucune écriture | ni `create`, ni `patch`, ni `delete` |

| Cluster | Jeton |
|---|---|
| kalecgos | celui du pod (`serviceAccountName: hermes`), projeté, renouvelé seul |
| malygos | Secret `hermes/hermes-token` (longue durée), copié à la main dans `secret/hermes` |

Copier le jeton malygos (après le sync de `service-account-malygos`, et à chaque rotation) ; rien n'est affiché :

```sh
T=$(kubectl --context admin@bleu-malygos -n hermes get secret hermes-token -o jsonpath='{.data.token}' | base64 -d)
CA=$(kubectl --context admin@bleu-malygos -n hermes get secret hermes-token -o jsonpath='{.data.ca\.crt}')
bao kv patch secret/hermes malygos_token="$T" malygos_ca="$CA"
unset T CA
```

Rotation : `kubectl --context admin@bleu-malygos -n hermes delete secret hermes-token` (révoque l'ancien ; ArgoCD le recrée), puis copier.

Vérifier (attendu : `yes`, `yes`, puis `no` partout) :

```sh
C=bleu-kalecgos   # puis bleu-malygos
AS=system:serviceaccount:hermes:hermes
kubectl --context admin@$C auth can-i list pods -A --as=$AS
kubectl --context admin@$C auth can-i list nodes --as=$AS
kubectl --context admin@$C auth can-i get secrets -A --as=$AS
kubectl --context admin@$C auth can-i get nodes/proxy --as=$AS
kubectl --context admin@$C auth can-i create pods/exec -A --as=$AS
kubectl --context admin@$C auth can-i delete pods -A --as=$AS
```

## Secrets (couche managed)

Hermes charge `/opt/data/.env` **par-dessus** l'environnement du pod (doc amont : managed > `~/.hermes/.env` > environnement), et le dashboard y écrit les secrets qu'on saisit (ex. Messaging → Webhook) : un secret passé en variable d'environnement peut être masqué sans que rien ne le montre. Les secrets passent donc par la couche **managed** d'Hermes (doc amont *user-guide/managed-scope*), chargée en dernier.

| Règle | |
|---|---|
| Où | `externalsecret.yaml` rend un fichier `.env` (`<nom Hermes>=<valeur>`) dans le Secret `hermes-managed`, monté en lecture seule sur `/etc/hermes-managed` (`HERMES_MANAGED_DIR`, dans `hermes.env`). Aucun secret en `envFrom` |
| Exception | `API_SERVER_KEY` aussi en variable du conteneur : sans elle, le script de démarrage de l'image (`docker/stage2-hook.sh`) en génère une dans `/opt/data/.env` |
| Priorité | une clé managed bat `/opt/data/.env` et l'environnement ; le dashboard et `hermes config set` refusent de l'écrire |
| Valeurs | sans espace, `$`, `#` ni guillemet (jetons alphanumériques) |
| Nouveau secret | champ dans `secret/hermes`, puis ligne `<NOM>={{ .champ }}` dans le `.env` du template et entrée `data` ; push, puis « Changer un secret » |
| Profils | une clé managed vaut pour **tous** les profils (`sre-agent` compris) et ne se surcharge pas par profil |

Contrôle : clés pinées vues par Hermes, aucune redéfinie dans le PVC (noms seulement) :

```sh
kubectl --context admin@bleu-kalecgos -n hermes exec hermes-0 -c hermes -- sh -c \
  '/opt/hermes/bin/hermes config show | grep -A1 "managed by"; echo "-- doublons PVC :"; grep -oE "^[A-Z_]+=" /etc/hermes-managed/.env | sed "s/^/^/" | grep -f - /opt/data/.env | cut -d= -f1'
# attendu : « Managed env keys: API_SERVER_KEY, HERMES_GITHUB_TOKEN, WEBHOOK_SECRET », rien après « doublons PVC : »
```

## Changer un secret

Hermes ne lit le fichier managed qu'au démarrage : redémarrer le pod.

```sh
bao kv patch secret/hermes <champ>="<valeur>"
kubectl --context admin@bleu-kalecgos -n hermes annotate externalsecret hermes-managed force-sync=$(date +%s) --overwrite
kubectl --context admin@bleu-kalecgos -n hermes delete pod hermes-0
```

GitHub : `github_token` → `HERMES_GITHUB_TOKEN` (Hermes retire `GITHUB_TOKEN`/`GH_TOKEN` du terminal, même en passthrough). Une fois par PVC : `terminal.env_passthrough: [HERMES_GITHUB_TOKEN]` dans `/opt/data/config.yaml` (sinon terminal et `execute_code` ne la voient pas). PAT fine-grained, dépôts choisis, expiration 90 j : Issues RW, Pull requests RW, Contents RO, Metadata RO, Projects RW (sinon PAT classic `repo` + `project`). Il agit en ton nom : pas d'approbation de tes propres PR. Rotation : UI OpenBao, puis les deux dernières commandes ci-dessus.

Discord : `DISCORD_BOT_TOKEN`, `DISCORD_HOME_CHANNEL`, `DISCORD_ALLOWED_USERS` (dans le secret : elle décide qui pilote l'agent ; jamais `DISCORD_ALLOW_ALL_USERS`). Champs dans `secret/hermes` **et** lignes dans le `.env` de `externalsecret.yaml`, dans cet ordre.

## Mémoire (holographic)

SQLite local, aucune clé ni service externe. Une fois par PVC :

```sh
kubectl --context admin@bleu-kalecgos -n hermes exec -i hermes-0 -c hermes -- sh -s <<'EOF'
export PATH="/opt/hermes/bin:/opt/hermes/.venv/bin:$PATH"
hermes config set memory.provider holographic
chown 10000:10000 /opt/data/config.yaml
EOF
kubectl --context admin@bleu-kalecgos -n hermes delete pod hermes-0
```

| Point | |
|---|---|
| Base | `/opt/data/memory_store.db` ; un `db_path` en `~` dans le `config.yaml` racine est hérité par tous les profils (une base partagée) |
| NumPy | absent de l'image en v2026.9.24 : `probe`, `reason`, `contradict` inertes (repli sur la recherche FTS) |
| Inspection | jamais ouvrir la base en root (un `-wal`/`-shm` root bloque la gateway) ; pas de `sqlite3` dans l'image |

## Agrandir le PVC

`volumeClaimTemplates` immuable et sans effet sur le PVC existant : deux opérations.

```sh
kubectl --context admin@bleu-kalecgos -n hermes delete statefulset hermes --cascade=orphan   # après le commit ; ArgoCD le recrée
kubectl --context admin@bleu-kalecgos -n hermes patch pvc data-hermes-0 -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
kubectl --context admin@bleu-kalecgos -n hermes get pvc data-hermes-0 -w                      # FileSystemResizePending se résout seul
```

## Repartir de zéro

Tout est perdu (pour récupérer : restauration Velero, [sauvegardes](sauvegardes.md)). `kubectl scale` est annulé par ArgoCD : `replicas: 0` par commit, puis :

```sh
kubectl --context admin@bleu-kalecgos -n hermes delete pvc data-hermes-0   # irréversible
```

`replicas: 1` par commit, puis « Premier boot sur PVC neuf ».

## Vérifier

```sh
kubectl --context admin@bleu-kalecgos -n hermes get sts,pod,pvc,externalsecret,httproute
kubectl --context admin@bleu-kalecgos -n hermes logs hermes-0 -f
kubectl --context admin@bleu-kalecgos -n velero get schedule hermes
```
