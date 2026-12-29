# Homelab gitops

GitOps de deux clusters Kubernetes (`bleu-malygos` infra, `bleu-kalecgos` worker), réconciliés par ArgoCD.

Docs : [architecture](doc/architecture.md) · [arborescence](doc/arborescence.md) · [secrets](doc/secrets.md) · [openbao](doc/openbao.md) · [authelia](doc/authelia.md) · [stockage](doc/stockage.md) · [certificats](doc/certificats.md) · [exposition](doc/exposition.md) · [sauvegardes](doc/sauvegardes.md) · [smtp](doc/smtp.md) · [supervision](doc/supervision.md) · [homepage](doc/homepage.md) · [bankwiz](doc/bankwiz.md) · [filon](doc/filon.md) · [miniflux](doc/miniflux.md) · [n8n](doc/n8n.md) · [shepod](doc/shepod.md) · [renovate](doc/renovate.md) · [décisions](doc/decisions.md)

## Déployé

Une ligne par composant ; Application ArgoCD `<comp>-<cluster-court>`. Versions : dans les `*.app.yaml` (Renovate).

| Composant | Couche | malygos | kalecgos | Namespace | Accès |
|---|---|:---:|:---:|---|---|
| CRDs Gateway API | boot | ✓ | ✓ | — | — |
| CRDs Prometheus Operator | boot | ✓ | ✓ | — | — |
| Cilium (CNI, LB-IPAM, Gateway API) | boot | ✓ | ✓ | `kube-system` | — |
| Sealed Secrets | boot | ✓ | | `kube-system` | — |
| ArgoCD (pilote les deux clusters) + app-of-apps | boot | ✓ | | `argocd` | [argocd](https://argocd.lan.wittner.tech) |
| Compte `argocd-manager` | boot | | ✓ | `kube-system` | — |
| RBAC : comptes `hermes` et `shepod-agent-tyr` (lecture seule du cluster, pour Hermes et l'agent tyr) | infra | ✓ | ✓ | `hermes`, `shepod` | — |
| OpenEBS LocalPV LVM | infra | ✓ | ✓ | `openebs` | — |
| cert-manager (Let's Encrypt DNS-01) | infra | ✓ | ✓ | `cert-manager` | — |
| External Secrets | infra | ✓ | ✓ | `external-secrets` | — |
| Gateway `lan` (wildcard `*.lan`) | infra | ✓ `.80` | ✓ `.85` | `gateway` | — |
| OpenBao | infra | ✓ | | `openbao` | [openbao](https://openbao.lan.wittner.tech) |
| Authelia (OIDC : ArgoCD, Grafana, OpenBao, Hermes) | infra | ✓ | | `authelia` | [auth](https://auth.lan.wittner.tech) |
| Velero (GCS) | infra | ✓ | ✓ | `velero` | — |
| Relais SMTP (Postfix → Resend) | infra | ✓ | ✓ | `smtp-relay` | — |
| CloudNativePG (opérateur Postgres) | infra | ✓ | ✓ | `cnpg-system` | — |
| Plugin barman-cloud (sauvegardes CNPG vers GCS) | infra | | ✓ | `cnpg-system` | — |
| kube-prometheus-stack | infra | ✓ complet | ✓ agent | `monitoring` | [grafana](https://grafana.lan.wittner.tech), [prometheus](https://prometheus.lan.wittner.tech), [alertmanager](https://alertmanager.lan.wittner.tech) |
| external-services (machines du LAN, relais vers kalecgos) | infra | ✓ | | `external-services` | [adguard](https://adguard.lan.wittner.tech), [ha](https://ha.lan.wittner.tech), [pve-ysera](https://pve-ysera.lan.wittner.tech), [z2m](https://z2m.lan.wittner.tech), [zyxel](https://zyxel.lan.wittner.tech), [homepage](https://homepage.lan.wittner.tech), [bankwiz-dev](https://bankwiz-dev.lan.wittner.tech), [filon](https://filon.lan.wittner.tech), [miniflux](https://miniflux.lan.wittner.tech), [n8n](https://n8n.lan.wittner.tech), [hermes](https://hermes.lan.wittner.tech), [hermes-api](https://hermes-api.lan.wittner.tech), [shepod](https://shepod.lan.wittner.tech) (relais) |
| Homepage | apps | | ✓ | `homepage` | [homepage](https://homepage.lan.wittner.tech) |
| Renovate (CronJob, GitHub App) | apps | | ✓ | `renovate` | — |
| bankwiz, env dev (appli maison, Postgres CNPG) | apps | | ✓ | `bankwiz-dev` | [bankwiz-dev](https://bankwiz-dev.lan.wittner.tech) |
| filon (appli maison, Postgres CNPG sauvegardé sur GCS) | apps | | ✓ | `filon` | [filon](https://filon.lan.wittner.tech) |
| Miniflux (lecteur RSS et Atom, Postgres CNPG sauvegardé sur GCS) | apps | | ✓ | `miniflux` | [miniflux](https://miniflux.lan.wittner.tech) |
| n8n (automatisation, Postgres CNPG sauvegardé sur GCS) | apps | | ✓ | `n8n` | [n8n](https://n8n.lan.wittner.tech) |
| Hermes Agent (agent IA, PVC sauvegardé par Velero) | apps | | ✓ | `hermes` | [hermes](https://hermes.lan.wittner.tech), [hermes-api](https://hermes-api.lan.wittner.tech) |
| Shepod (harness d'agents de code : core, 1 agent, Postgres CNPG) | apps | | ✓ | `shepod` | [shepod](https://shepod.lan.wittner.tech) |

Hors dépôt (Proxmox `vert-ysera`) : AdGuard Home (DNS), Home Assistant, Zigbee2MQTT, client NetBird.

## À faire plus tard

Sujets reportés volontairement, à reprendre au besoin.

| Sujet | Quoi | Où |
|---|---|---|
| Control plane Talos | métriques scheduler, controller-manager, etcd servies sur `127.0.0.1` : les ouvrir puis réactiver | `homelab_talos`, puis `components/kube-prometheus-stack/values.yaml` |
| Cilium et Hubble | métriques (agent, opérateur, Envoy, Hubble) + ServiceMonitors ; en option Hubble Relay et UI (`hubble.lan.wittner.tech`) | `components/cilium/values.yaml` |
| Audit OpenBao | journal des accès au coffre | `homelab_terraform`, [openbao](doc/openbao.md) |
| Reloader | redémarrer un pod quand un Secret ESO lu au démarrage change (aujourd'hui : `grafana-admin`, à la main) | nouveau composant |
| Widgets Homepage à identifiants | AdGuard, Proxmox (`PVEAuditor`), Home Assistant : OpenBao → ESO → `HOMEPAGE_VAR_*` (va avec Reloader) | `clusters/bleu-kalecgos/homepage/` |
| Sauvegardes CNPG de bankwiz | `ObjectStore` + `plugins` + `ScheduledBackup` comme filon ; sujet `bankwiz-dev/bankwiz-db` dans `cnpg.tf` | `homelab_terraform`, [sauvegardes](doc/sauvegardes.md) |
| Sauvegardes CNPG de shepod | `ObjectStore` + `plugins` + `ScheduledBackup` comme filon ; sujet `shepod/shepod-db` dans `cnpg.tf` | `homelab_terraform`, [sauvegardes](doc/sauvegardes.md) |
| Restauration OpenBao en prod | remise en place d'un snapshot raft (`-force`) jamais testée ; la restauration à côté l'est | [sauvegardes](doc/sauvegardes.md) |
| NetBird | second peer routeur dans un cluster, en redondance du CT Proxmox | — |
| OIDC : Proxmox | realm OpenID ; client dans `clients.yml` | [authelia](doc/authelia.md) |
| Prometheus, Alertmanager sans authentification | pas de forward-auth sur le Gateway Cilium : oauth2-proxy devant chacun | `clusters/bleu-malygos/kube-prometheus-stack/` |
