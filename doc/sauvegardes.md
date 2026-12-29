# Sauvegardes

Volumes et OpenBao par Velero ; bases Postgres par le plugin barman-cloud de CloudNativePG ([plus bas](#bases-postgres-cnpg)).

## Velero

| Fichier | Rôle |
|---|---|
| `components/velero/values.yaml` | plugin GCP, node-agent (Kopia), identifiants WIF (jeton projeté + ConfigMap) |
| `components/velero/manifests/namespace.yaml` | `velero`, PSA `privileged` (node-agent) |
| `clusters/<nom>/velero/values.yaml` | BackupStorageLocation : bucket `homelab-velero-<nom>-050ff71f` |
| `clusters/<nom>/velero/manifests/gcp-credentials.yaml` | ConfigMap `velero-gcp` (`terraform output -json velero`, pas de secret) |
| `clusters/bleu-malygos/velero/manifests/schedule-openbao.yaml` | OpenBao chaque nuit (03:00 UTC), 30 jours |
| `clusters/bleu-kalecgos/velero/manifests/schedule-hermes.yaml` | Hermes (PVC) chaque nuit (03:00 UTC), 30 jours ; SQLite copiés à chaud |

Côté `homelab_terraform` : `gcp/homelab/velero.tf` (buckets, comptes, Workload Identity Federation), `openbao/bleu-malygos/raft_snapshot.tf` (rôle du hook).

### Fonctionnement

| Point | Choix |
|---|---|
| Identifiants | aucune clé : jeton du compte `velero/velero-server` échangé contre le compte GCP `velero-<nom>` |
| Volumes | copie des fichiers par le node-agent (Kopia) ; snapshots CSI impossibles (lvm-localpv ne restaure pas un snapshot thick) |
| OpenBao | hook avant copie : `bao operator raft snapshot save /openbao/data/openbao.snap`, auth par le jeton du pod |

Limites :
- pas d'URL signées avec ces identifiants : `velero backup logs`, `download`, `describe --details` échouent ; logs via `kubectl logs -l name=velero -c velero` ;
- dépôt Kopia chiffré avec le mot de passe par défaut de Velero : la protection, c'est l'accès au bucket (et OpenBao reste chiffré par sa clé d'unseal).

Un cluster à la fois :

```sh
# malygos
C=bleu-malygos  CTX=bleu-malygos

# kalecgos
C=bleu-kalecgos CTX=bleu-kalecgos
```

### CLI : `script/velero.sh`

kubectl + binaire `velero` du pod serveur, rien à installer. `cluster` : `malygos` | `kalecgos`.

| Commande | Effet |
|---|---|
| `script/velero.sh` / `status [cluster]` | stockage, node-agent, schedules (les deux clusters par défaut) |
| `list [cluster]` | sauvegardes : schedule, phase, erreurs, début, expiration |
| `run <cluster> <schedule>` | sauvegarde immédiate depuis un schedule |
| `describe <cluster> <backup>` | détail (sans `--details`) |
| `logs <cluster> <backup>` | lignes du serveur Velero pour cette sauvegarde (vie du pod seulement) |
| `delete <cluster> <backup>` | supprime sauvegarde et données, après confirmation `oui` |

### Vérifier

```sh
kubectl --context $CTX -n velero get backupstoragelocation   # PHASE Available
kubectl --context $CTX -n velero get ds node-agent           # READY = nb de nœuds
```

### Sauvegarder OpenBao à la main (malygos)

```sh
# pod du serveur (deploy/velero peut tomber sur un node-agent : mêmes labels)
P=$(kubectl --context bleu-malygos -n velero get pods -l name=velero -o name)
kubectl --context bleu-malygos -n velero exec $P -c velero -- \
  /velero backup create --from-schedule openbao --wait
kubectl --context bleu-malygos -n velero get backups
kubectl --context bleu-malygos -n velero get podvolumebackups   # Completed
```

### Restaurer OpenBao

Toujours dans un namespace à part : dans `openbao`, ArgoCD (selfHeal) recrée aussitôt le StatefulSet et son PVC vide.

**1. Restaurer à côté** (testé le 2026-10-24 : données, clé d'unseal et utilisateur `jbwittner` revenus)

```sh
P=$(kubectl --context bleu-malygos -n velero get pods -l name=velero -o name)
kubectl --context bleu-malygos -n velero exec $P -c velero -- /velero backup get
kubectl --context bleu-malygos -n velero exec $P -c velero -- \
  /velero restore create openbao-restore --from-backup <backup> \
  --namespace-mappings openbao:openbao-restore --wait
kubectl --context bleu-malygos -n openbao-restore exec -it openbao-0 -- bao operator unseal   # clé d'origine
```

Les copies portent l'annotation de suivi d'ArgoCD : `openbao-malygos` les affiche et reste `Progressing` tant qu'elles sont là.

**2. Remettre en prod** (pas encore testé)

```sh
kubectl --context bleu-malygos -n openbao-restore cp openbao-0:/openbao/data/openbao.snap ~/openbao.snap
```

Sur l'OpenBao de prod (vide après une reconstruction : `bao operator init` + unseal provisoires) :

```sh
kubectl --context bleu-malygos -n openbao cp ~/openbao.snap openbao-0:/tmp/openbao.snap
kubectl --context bleu-malygos -n openbao exec -it openbao-0 -- \
  sh -c 'bao login && bao operator raft snapshot restore -force /tmp/openbao.snap'   # token root provisoire
kubectl --context bleu-malygos -n openbao exec -it openbao-0 -- bao operator unseal  # clé d'origine
```

**3. Ménage**

```sh
PV=$(kubectl --context bleu-malygos -n openbao-restore get pvc data-openbao-0 -o jsonpath='{.spec.volumeName}')
kubectl --context bleu-malygos delete namespace openbao-restore
kubectl --context bleu-malygos -n openebs delete lvmvolume $PV
kubectl --context bleu-malygos delete pv $PV
kubectl --context bleu-malygos -n velero exec $P -c velero -- /velero restore delete openbao-restore --confirm
command rm ~/openbao.snap
```

## Bases Postgres (CNPG)

Plugin barman-cloud (`plugin-barman-cloud-kalecgos`, namespace `cnpg-system`) : sidecar dans chaque pod Postgres, WAL archivés en continu + sauvegarde complète planifiée, restauration à un instant donné.

| Fichier | Rôle |
|---|---|
| `clusters/bleu-kalecgos/plugin-barman-cloud/plugin-barman-cloud.app.yaml` | plugin (chart officiel), CRD `ObjectStore`, certificats mTLS par cert-manager |
| `clusters/bleu-kalecgos/filon/manifests/database.yaml` | `Cluster` : `plugins` (archiveur WAL), jeton WIF projeté ; `ScheduledBackup` |
| `clusters/bleu-kalecgos/filon/manifests/objectstore.yaml` | `ObjectStore` : dossier de la base, rétention, `GOOGLE_APPLICATION_CREDENTIALS` du sidecar |
| `clusters/bleu-kalecgos/n8n/manifests/{database,objectstore}.yaml` | idem pour la base de n8n (dossier `n8n`, 02:30 UTC) |
| `clusters/bleu-kalecgos/miniflux/manifests/{database,objectstore}.yaml` | idem pour [Miniflux](miniflux.md) (dossier `miniflux`, 02:45 UTC) |

Côté `homelab_terraform` : `gcp/homelab/cnpg.tf` (bucket `homelab-cnpg-bleu-kalecgos-4d5b2c8d`, compte `cnpg-bleu-kalecgos`, provider WIF `cnpg`, sujets autorisés).

| Point | Choix |
|---|---|
| Identifiants | aucune clé : jeton du compte `<namespace>/<cluster>` (audience `gcp-wif`, `projectedVolumeTemplate` → `/projected/gcp`) échangé contre `cnpg-bleu-kalecgos` ; `googleCredentials.gkeEnvironment: true` = identifiants par défaut de Google ; `GOOGLE_CLOUD_PROJECT` dans `spec.env` du Cluster, hérité par le sidecar (projet non déduit hors GKE) ; un changement d'`instanceSidecarConfiguration` n'est pris qu'au redémarrage de l'instance |
| Bucket | un pour kalecgos, un dossier par base (`destinationPath`) |
| Rétention | `retentionPolicy` de l'`ObjectStore` (Barman purge) ; soft delete GCS 7 jours en plus |
| Nouvelle base | sujet dans `local.cnpg_subjects` (`cnpg.tf`, `make apply`), puis `ObjectStore` + `plugins` + `projectedVolumeTemplate` + ConfigMap d'identifiants (modèle : filon) |

### Vérifier

Dashboard Grafana `Backups — cnpg` ; à la main :

```sh
kubectl --context bleu-kalecgos -n filon get cluster filon-db -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")]}'   # status True
kubectl --context bleu-kalecgos -n filon get backups                                   # PHASE completed
kubectl --context bleu-kalecgos -n filon get objectstore filon-db -o jsonpath='{.status}'   # firstRecoverabilityPoint
```

### Sauvegarde à la main

```sh
kubectl --context bleu-kalecgos -n filon create -f - <<'YAML'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  generateName: filon-db-manual-
spec:
  cluster:
    name: filon-db
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
YAML
```

### Restaurer (pas encore testé)

Toujours dans un nouveau `Cluster`, à côté : `bootstrap.recovery` depuis l'`ObjectStore` (cible `recoveryTarget.targetTime` pour un instant donné). Son compte (nom du nouveau Cluster) doit figurer dans `local.cnpg_subjects`. Doc : [CNPG, recovery](https://cloudnative-pg.io/plugin-barman-cloud/docs/usage/#restoring-a-cluster).
