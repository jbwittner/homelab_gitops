# Mimiron, agent de développement de Shepod

L’Application `shepod-kalecgos` gère la VM `shepod-agent-mimiron` dans `shepod`, depuis [agent-mimiron/](../clusters/bleu-kalecgos/shepod/manifests/agent-mimiron/). Elle rejoint le [core existant](shepod.md) en WebSocket sur 8081. Le service de l’agent écoute sur 18082 pour laisser 8082 au projet en développement.

| Ressource | Choix |
|---|---|
| VM | Debian 13 amd64, 4 vCPU partagés (réservation de 2), 8 Gio de RAM, démarrage automatique |
| Volumes CDI | 20 Gio système et 60 Gio pour Docker et le répertoire personnel, sur le même nœud OpenEBS LVM. Prévoir la marge CDI et le surcoût KubeVirt |
| Agent | Image construite dans la VM depuis `shepod-agent` au tag du core. Node.js 24, Corepack, Compose, Buildx, Chromium et Playwright |
| Docker | Socket et réseau de la VM. Même chemin `/home/node` pour les montages. L’agent a les droits root dans cette VM, y compris sur ses identifiants |
| Réseau | Pas de Service ni de route. NetworkPolicy sur le pod de la VM, entrées interdites, sorties DNS, core 8081 et Web IPv4 hors plages privées. Aucun kubeconfig |
| Interface | MAC stable dans la VM pour que la configuration DHCP de cloud-init reste valable quand KubeVirt recrée le pod. Ne pas la réutiliser pour une autre VM |
| DNS | Le conteneur de Mimiron interroge directement le Service `kube-dns` de Kalecgos. Si sa ClusterIP change, adapter `--dns` dans `start` |
| Supervision | Métriques VM via KubeVirt, santé Docker sur `/livez` au port `SHEPOD_HTTP_PORT`, état de connexion dans Shepod |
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

Dans la VM, attendre la construction de l’image, puis connecter Codex une fois par code avec le compte prévu pour Mimiron. Autoriser la connexion par code dans ChatGPT au préalable.

```sh
cloud-init status --wait
sudo systemctl status mimiron --no-pager
sudo docker exec mimiron getent hosts shepod-core.shepod.svc.cluster.local
sudo docker inspect --format '{{.State.Health.Status}}' mimiron
sudo docker exec -it mimiron codex login --device-auth
sudo docker exec mimiron gh api installation/repositories --jq '.repositories[].full_name'
sudo docker exec mimiron sh -ec 'node -v && docker version && docker compose version && docker buildx version && playwright --version'
sudo docker exec mimiron curl -fsS http://127.0.0.1:18082/readyz
```

Attendu, seul `jbwittner/shepod` est listé, le contrôle de santé réussit et les deux agents apparaissent dans Shepod. Refaire le contrôle GitHub après une heure pour confirmer la rotation. Demander à Mimiron de cloner Shepod, puis de lancer `pnpm install --frozen-lockfile` et `pnpm check` avec le PostgreSQL de test. Utiliser les simulations du dépôt pour les fournisseurs IA. Ne pas réutiliser les identifiants de production.

## Maintenance

- Le [script de mise à jour](shepod.md#mise-à-jour) modifie aussi le Dockerfile. Après synchronisation des fichiers via virtiofs et hors tâche active, lancer `sudo systemctl restart mimiron` dans la VM. Le service reconstruit l’image et conserve les sessions. Le code cloud-init ne s’exécute qu’au premier démarrage.
- Les jetons GitHub sont renouvelés par ESO toutes les 30 minutes et relus par appel. Une rotation de `core_token` demande de relancer le core et le service après synchronisation.
- BuildKit limite son cache à environ 8 Go. Surveiller `df -h /srv/mimiron` et `sudo docker system df`. Ne pas supprimer les volumes des projets.
- Pour retirer Mimiron, arrêter le service, retirer son entrée du core par PR et relancer ce dernier après synchronisation. Révoquer les accès et retirer son profil. Retirer uniquement `agent-mimiron` du Kustomize de Shepod. ArgoCD demande confirmation avant de supprimer la VM (`Prune=confirm`). Conserver les travaux avant de confirmer, car les DataVolume et PVC peuvent disparaître avec la VM.
