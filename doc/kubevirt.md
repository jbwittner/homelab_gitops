# Machines virtuelles sur bleu-kalecgos

`kubevirt-kalecgos` (infra) installe les deux opérateurs depuis les manifestes de release. Les versions sont dans [kustomization.yaml](../clusters/bleu-kalecgos/kubevirt/manifests/kustomization.yaml). ArgoCD utilise le server-side apply pour les grandes CRD. Pas de prune automatique.

| Composant | Rôle |
|---|---|
| KubeVirt | VM avec KVM, namespace `kubevirt` privilégié pour les composants système |
| CDI | Import des images sur PVC, namespace `cdi`. Attend le consommateur avec `openebs-lvm` |
| Supervision | ServiceMonitor des opérateurs, Prometheus dans `monitoring` |

## Avant fusion

- Vérifier la virtualisation CPU dans le BIOS et KVM sous [Talos](https://docs.siderolabs.com/talos/v1.13/advanced-guides/install-kubevirt). Pas de repli sur l’émulation.
- Vérifier la [compatibilité Kubernetes](https://kubevirt.io/user-guide/release_notes/) et l’absence d’une autre installation. Une mise à jour des opérateurs touche tout le cluster.

## Après synchronisation

```sh
kubectl --context bleu-kalecgos -n kubevirt get kubevirt,pods,servicemonitors
kubectl --context bleu-kalecgos get cdi
kubectl --context bleu-kalecgos -n cdi get pods,servicemonitors
kubectl --context bleu-kalecgos get nodes -o 'custom-columns=NODE:.metadata.name,KVM:.status.allocatable.devices\.kubevirt\.io/kvm'
kubectl --context bleu-kalecgos -n openebs get lvmnodes -o 'custom-columns=NODE:.metadata.name,FREE:.volumeGroups[*].free'
```

Attendre les deux phases `Deployed` et un nœud avec KVM et de la place dans le VG avant de proposer une VM. Vérifier aussi ses réservations CPU et mémoire. Le [stockage local](stockage.md) ne permet pas de migration à chaud entre nœuds.

## Retrait

Inventorier d’abord VM, DataVolume et PVC sur tous les namespaces. Les deux opérateurs bloquent la désinstallation avec des workloads. Retirer l’Application laisse les ressources en place. Prévoir un retrait supervisé des instances avant les opérateurs, et des CRD en dernier. Supprimer une CRD détruit ses instances.
