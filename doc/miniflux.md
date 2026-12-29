# Miniflux

[Lecteur RSS et Atom](https://github.com/miniflux/v2) sur kalecgos, namespace `miniflux`. Comme Homepage, Kustomize et image officielle en l'absence de chart officiel. Tag initial `2.3.4`, puis mises à jour habituelles de Renovate.

| Fichier sous `clusters/bleu-kalecgos/miniflux/` | Rôle |
|---|---|
| `miniflux.app.yaml` | Application `miniflux-kalecgos`, couche `apps` |
| `manifests/deployment.yaml` | un pod, migrations au démarrage, brève coupure lors des mises à jour (`Recreate`) |
| `manifests/database.yaml` | CloudNativePG `miniflux-db`, une instance, 5 Gi locaux, base et rôle `miniflux`, URI fournie par CNPG (`miniflux-db-app`), PodMonitor |
| `manifests/{objectstore,gcp-credentials}.yaml` | [sauvegardes](sauvegardes.md#bases-postgres-cnpg) Barman sur GCS par WIF, WAL continus, première complète immédiate puis 02:45 UTC, rétention 30 jours |
| `manifests/externalsecret.yaml` | OpenBao `secret/miniflux` → `miniflux-admin` et `miniflux-metrics` |
| `manifests/{httproute,service}.yaml` | [accès LAN](https://miniflux.lan.wittner.tech) via le wildcard DNS et le [relais HTTPS](../clusters/bleu-malygos/external-services/manifests/miniflux.yaml) de malygos |
| `manifests/servicemonitor.yaml` | agent Prometheus → `/metrics` sur le port `http` du Service. [Miniflux vérifie](https://github.com/miniflux/v2/blob/2.3.4/internal/http/server/metrics.go) le réseau des pods et les identifiants de collecte |

## Avant la fusion

1. Dans `homelab_terraform`, ajouter `system:serviceaccount:miniflux:miniflux-db` à `local.cnpg_subjects` (`gcp/homelab/cnpg.tf`) et lancer `make apply` depuis `gcp/homelab`. Sans cette autorisation, les WAL s'accumulent sur le volume local.
2. Choisir un identifiant et conserver le mot de passe admin dans le gestionnaire de mots de passe. Créer le secret une seule fois depuis un terminal Bash connecté à [OpenBao](openbao.md). Saisir le mot de passe à l'invite.

```bash
export BAO_ADDR=https://openbao.lan.wittner.tech
read -r -p 'Identifiant Miniflux : ' ADMIN_USER
read -rs -p 'Mot de passe admin : ' ADMIN_PW
echo
printf %s "$ADMIN_PW" | bao kv put -cas=0 secret/miniflux \
  admin_username="$ADMIN_USER" admin_password=- metrics_password="$(openssl rand -hex 32)"
unset ADMIN_USER ADMIN_PW
```

Si le chemin existe, vérifier les trois champs et compléter les champs manquants avec `bao kv patch`. Miniflux [ignore un compte déjà créé](https://github.com/miniflux/v2/blob/2.3.4/internal/cli/create_admin.go). Changer son mot de passe dans Miniflux, puis mettre OpenBao à jour. Après rotation du mot de passe de collecte, attendre la synchronisation ESO et redémarrer le Deployment.

## Après la fusion

```sh
kubectl --context bleu-malygos -n argocd get application miniflux-kalecgos
kubectl --context bleu-malygos -n external-services get httproute,backendtlspolicy
kubectl --context bleu-kalecgos -n miniflux get externalsecret,pod,pvc,httproute,servicemonitor,podmonitor
kubectl --context bleu-kalecgos -n miniflux get clusters.postgresql.cnpg.io,objectstore,scheduledbackup,backups.postgresql.cnpg.io
kubectl --context bleu-kalecgos -n miniflux get cluster.postgresql.cnpg.io miniflux-db -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}'
curl -fsS https://miniflux.lan.wittner.tech/readiness
```

Attendre `Synced/Healthy`, les deux ExternalSecrets prêts, `ContinuousArchiving=True`, une sauvegarde `completed` et la réponse `OK`. Tester la connexion via la tuile Homepage. Dans [Prometheus](https://prometheus.lan.wittner.tech), vérifier les deux cibles à 1 et la présence de la métrique applicative après la première collecte.

```promql
up{cluster="bleu-kalecgos",namespace="miniflux"}
miniflux_users{cluster="bleu-kalecgos",namespace="miniflux"}
```
