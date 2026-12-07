> Historical review notes; superseded by [v4 review](stage3-review.md).

# Stage 2 review

38 source files imported: 8 host-monitoring files in the main tree and 30 incomplete automation files in `review-only/`. The upstream review manifest held these 15 files back:

- `docker/nas-mediasrv/compose.yaml` — personal_reference
- `kubernetes/helm/prometheus-stack/values.yaml` — credential_review
- `kubernetes/manifests/cert-manager/clusterissuer.yaml` — credential_review
- `kubernetes/manifests/cert-manager/ek-internal-certificate.yaml` — credential_review
- `kubernetes/manifests/cert-manager/wildcard-certificate.yaml` — credential_review
- `kubernetes/manifests/homepage/homepage.yaml` — credential_review, long_encoded_value
- `kubernetes/manifests/traefik/tlsstore.yaml` — credential_review
- `kubernetes/monitoring/uptime-kuma/scrape-config.yaml` — credential_review
- `scripts/backup/backup-retention.sh` — destructive_operation
- `scripts/backup/pull-configuration.sh` — credential_review, uuid, destructive_operation
- `scripts/backup/pull-databases.sh` — credential_review, uuid, destructive_operation
- `scripts/backup/pull-projects.sh` — credential_review, uuid, destructive_operation
- `scripts/backup/staging-manager.sh` — credential_review, uuid
- `scripts/host/homelab-docker-rotate-service.sh` — uuid
- `scripts/host/homelab-monitoring-backup.sh` — credential_review, destructive_operation, personal_reference

No private export or raw stage2 manifest included. The hostname guards were changed to example names, not removed. Public release and license review remain pending.
