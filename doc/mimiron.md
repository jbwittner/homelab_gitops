# Mimiron, agent de développement de Shepod

L’Application `shepod-kalecgos` gère la VM `shepod-agent-mimiron` dans `shepod`, depuis [agent-mimiron/](../clusters/bleu-kalecgos/shepod/manifests/agent-mimiron/). Elle rejoint le [core existant](shepod.md) en WebSocket sur 8081. Le service de l’agent écoute sur 18082 pour laisser 8082 au projet en développement.

| Ressource | Choix |
|---|---|
| VM | Debian 13 amd64, 4 vCPU partagés (réservation de 2), 8 Gio de RAM, démarrage automatique |
| Volumes CDI | 20 Gio système et 60 Gio pour Docker et le répertoire personnel, sur le même nœud OpenEBS LVM. Prévoir la marge CDI et le surcoût KubeVirt |
| Agent | Service systemd natif sous le compte `mimiron`. Node.js 24 et [paquet npm officiel](https://github.com/jbwittner/shepod/pkgs/npm/shepod-agent) du même commit que le core. Corepack, Compose, Buildx, Chromium et Playwright sont disponibles dans Debian |
| Docker | Les projets utilisent le moteur de la VM. L’appartenance au groupe `docker` donne des droits équivalents à root dans cette VM |
| Réseau | Pas de Service ni de route. NetworkPolicy sur le pod de la VM, entrées interdites, sorties DNS, core 8081 et Web IPv4 hors plages privées. Aucun kubeconfig |
| Interface | MAC stable dans la VM pour que la configuration DHCP de cloud-init reste valable quand KubeVirt recrée le pod. Ne pas la réutiliser pour une autre VM |
| DNS | `systemd-resolved` envoie les requêtes `cluster.local` au Service `kube-dns` de Kalecgos. Si sa ClusterIP change, adapter `install` |
| Supervision | Métriques VM via KubeVirt, service systemd, sonde HTTP locale `/livez` et état de connexion dans Shepod |
| Argo CD | KubeVirt transmet `argocd.argoproj.io/ignore-restart-policy` au pod `virt-launcher`. Argo CD tient ainsi compte de `Ready` malgré `restartPolicy: Never`. Vérifier séparément la disponibilité de Mimiron avec `/readyz` |
| Données | Pas de sauvegarde Velero. Pousser les branches utiles. Ne jamais copier ou restaurer la session Codex |

## Avant fusion

1. Vérifier KubeVirt et CDI en phase `Deployed`, KVM et la place sur un même nœud. Voir `doc/kubevirt.md`. Une VM sur disque local ne migre pas à chaud.
2. Dans `jbwittner/shepod-profiles`, ajouter le profil `profiles/agent-mimiron` et l’entrée `agents.mimiron` à `shepod.yaml`. Vérifier sa prise en compte dans Configuration.
3. Vérifier que l’installation GitHub App ne couvre que `jbwittner/shepod`, avec protection de `main` sans contournement. Le générateur ESO limite aussi le jeton à ce dépôt. Droits en écriture sur le contenu, les issues et les PR, en lecture sur Actions.
4. Dans une session OpenBao autorisée, renseigner les champs suivants. Utiliser une clé SSH de maintenance dédiée. La clé privée SSH reste sur le poste. La clé privée GitHub reste côté ESO. Le core a besoin de `core_token` dès la fusion.

```sh
# Nouveau chemin seulement. Pour un chemin existant, utiliser bao kv patch sur les seuls champs à modifier.
bao kv put secret/shepod/agent-mimiron \
  core_token="$(openssl rand -hex 32)" \
  github_app_private_key=@/chemin/vers/mimiron.pem \
  ssh_public_key=@/chemin/vers/mimiron.pub
```

## Première mise en service

Attendre la synchronisation de `shepod-kalecgos`. Vérifier que les ExternalSecret sont prêts et que celui du core a été rafraîchi depuis la fusion. Relancer le core hors conversation active, car il ne lit les jetons qu’au démarrage. Son unique réplique sera brièvement indisponible.

```sh
kubectl --context bleu-kalecgos -n shepod get externalsecret,vm,vmi,dv,pvc
kubectl --context bleu-kalecgos -n shepod rollout restart deployment/shepod-core
virtctl --context bleu-kalecgos -n shepod ssh -i /chemin/vers/mimiron debian@vm/shepod-agent-mimiron
```

Sur un disque neuf, attendre la fin de `cloud-init status --wait` dans Debian. Le premier démarrage prépare Docker et les montages. Installer ensuite le paquet comme sur une VM existante.

## Installation native et migration

Attendre la synchronisation Argo CD et la présence de `/opt/mimiron/install` dans Debian. Si le montage virtiofs reste ancien, attendre la prochaine recréation de l’instance ou la planifier hors tâche active. Ne pas supprimer la VM ni les volumes.

Préparer un [jeton personnel GitHub classique](https://github.com/settings/tokens) temporaire limité à `read:packages`. Le registre npm de GitHub exige une authentification, même pour ce paquet public. Le saisir uniquement à l’invite masquée de l’installateur dans la VM. Il ne sert ni au service ni à Git. Le révoquer après installation.

Lancer la commande suivante dans la VM hors tâche active. Lors de la migration, éviter de redémarrer l’ancien service après la synchronisation, son script de lancement a été remplacé.

```sh
sudo sh /opt/mimiron/install
```

L’installation prépare les outils dans Debian, puis arrête l’ancien service. Elle conserve le montage de `/srv/mimiron/home` sur `/home/node` et transfère les fichiers de l’UID 1000 au compte `mimiron`. La connexion Codex reste sur le même disque. Le service systemd lance Node.js sur la VM. Les conteneurs Docker restent disponibles pour le développement.

## Vérifications dans Debian

```sh
sudo systemctl status mimiron --no-pager
ps -o user,comm,args -p "$(systemctl show -p MainPID --value mimiron)"
sudo docker ps --filter 'name=^/mimiron$'
getent hosts shepod-core.shepod.svc.cluster.local
curl -fsS http://127.0.0.1:18082/livez
sudo -Hu mimiron gh api installation/repositories --jq '.repositories[].full_name'
sudo -Hu mimiron sh -ec 'cd && node -v && docker version && docker compose version && docker buildx version && playwright --version'
curl -sS http://127.0.0.1:18082/readyz
```

Attendre un processus `node` sous `mimiron` et aucun conteneur du même nom. Si `/readyz` demande la connexion ChatGPT, autoriser la connexion par code dans ChatGPT et exécuter dans la VM, hors tâche active, puis vérifier à nouveau.

```sh
sudo systemctl stop mimiron
sudo -Hu mimiron sh -ec 'cd && exec codex login --device-auth'
sudo systemctl start mimiron
curl -fsS http://127.0.0.1:18082/readyz
```

Attendu, seul `jbwittner/shepod` est listé, le contrôle de santé réussit et les deux agents apparaissent dans Shepod. Refaire le contrôle GitHub après une heure pour confirmer la rotation. Demander à Mimiron de cloner Shepod, puis de lancer `pnpm install --frozen-lockfile` et `pnpm check` avec le PostgreSQL de test. Utiliser les simulations du dépôt pour les fournisseurs IA. Ne pas réutiliser les identifiants de production.

## Maintenance

- Après [mise à jour du core](shepod.md#mise-à-jour), vérifier la nouvelle référence dans `/opt/mimiron/core-image`. Hors tâche active, relancer `sudo sh /opt/mimiron/install` avec un jeton temporaire. Pour un simple redémarrage, `sudo systemctl restart mimiron` suffit sans jeton npm.
- Les jetons GitHub sont renouvelés par ESO toutes les 30 minutes et relus par appel. Une rotation de `core_token` demande de relancer le core et le service après synchronisation.
- BuildKit limite son cache à environ 8 Go. Surveiller `df -h /srv/mimiron` et `sudo docker system df`. Ne pas supprimer les volumes des projets.
- Pour retirer Mimiron, arrêter le service, retirer son entrée du core par PR et relancer ce dernier après synchronisation. Révoquer les accès et retirer son profil. Retirer uniquement `agent-mimiron` du Kustomize de Shepod. ArgoCD demande confirmation avant de supprimer la VM (`Prune=confirm`). Conserver les travaux avant de confirmer, car les DataVolume et PVC peuvent disparaître avec la VM.
