![Validation](https://github.com/kurtulusoz/HomeLab/actions/workflows/validate.yml/badge.svg)
![License](https://img.shields.io/badge/License-GPLv3-blue.svg)
![Platform](https://img.shields.io/badge/Platform-Linux-orange)
![Kubernetes](https://img.shields.io/badge/Kubernetes-K3s-326CE5)
![Docker](https://img.shields.io/badge/Docker-Compose-2496ED)
![Monitoring](https://img.shields.io/badge/Monitoring-Prometheus-E6522C)

# HomeLab — Self-hosted Infrastructure Reference

[English](README.md) | [Türkçe](README.tr.md)

A practical, modular HomeLab and VPS infrastructure reference built around **K3s, Docker, Prometheus, Grafana, Loki, Alloy, Homepage, Jellyfin, Samba, Uptime Kuma and Tailscale**. It brings local services, remote server monitoring, secure access and backup design into a single, maintainable project.

This repository is derived from a working personal HomeLab and a Contabo VPS. It is intended for self-hosting enthusiasts, developers and system administrators who want to learn from a real infrastructure setup or build a similar environment with their own hardware and VPS provider.

> **Status — reference / review candidate.** The exported configurations have been anonymized and statically validated. They are not a fully automated installer or a production-ready distribution. A fresh end-to-end deployment has not been tested. Backup and migration automation under `review-only/` is deliberately disabled. Review every module before use.

## Contents

- [Architecture](#architecture)
- [Reference environment](#reference-environment)
- [Repository structure](#repository-structure)
- [Installation and configuration](#installation-and-configuration)
- [Monitoring and dashboards](#monitoring-and-dashboards)
- [Centralized logging](#centralized-logging)
- [VPS operations](#vps-operations)
- [Backup and recovery](#backup-and-recovery)
- [Security and maintenance](#security-and-maintenance)
- [Validation and project status](#validation-and-project-status)
- [License and references](#license-and-references)

## Architecture

The HomeLab is the central management, observability and backup node. The VPS hosts independent Docker applications and exposes selected monitoring endpoints only through a private network. Remote backup transfers use a separate restricted SSH connection.

```mermaid
flowchart LR
    U[LAN / authorized remote clients]
    T[Tailscale private network]
    subgraph H[HomeLab - single-node Linux server]
        I[Traefik / internal TLS]
        K[K3s / Helm]
        P[Prometheus / Grafana]
        L[Alloy / Loki]
        HP[Homepage / Headlamp]
        D[Docker services]
        M[Jellyfin / Samba / AdGuard Home]
        UK[Uptime Kuma / cAdvisor]
        S[(Persistent disks / NAS)]
        B[Restic / GPG backup design]
        I --> HP
        I --> P
        I --> D
        K --> P
        K --> L
        K --> HP
        D --> M
        D --> UK
        D -->|Logs and metrics| L
        UK -->|Metrics| P
        P --> S
        L --> S
        B --> S
    end
    subgraph V[VPS - Contabo or another provider]
        N[Nginx / Certbot]
        A[Docker applications / databases]
        E[Node Exporter / cAdvisor]
        N --> A
    end
    U -->|Private LAN access| I
    U --> T
    T --> I
    P -->|Scrape via Tailscale| E
    UK -->|HTTPS availability checks| N
    B -.->|Restricted SSH pull| A
```

The backup path in the diagram describes the reference architecture, not an enabled installer in this repository. The single-node design prioritizes simplicity and efficient use of existing hardware rather than high availability.

<p align="center">
  <img src="docs/images/homelab_screen.png"
       alt="HomeLab Infrastructure Dashboard"
       width="900">
</p>

## Reference environment

The following values are historical reference settings, not mandatory requirements or the latest available versions.

| Component | Reference configuration |
| --- | --- |
| HomeLab host | Ubuntu 26.04.1 LTS, AMD Ryzen 5 PRO 2400GE / Vega, 8 logical CPUs, approximately 22 GiB RAM |
| VPS | AlmaLinux 9.9, 6 vCPUs, approximately 11.4 GiB RAM, Docker 29.4.2, SELinux enforcing |
| Kubernetes | Single-node K3s v1.37.2+k3s1 |
| System storage | NVMe / ext4 on HomeLab; XFS on VPS |
| Persistent data disk | Approximately 1.8 TiB ext4, mounted at `/mnt/homelab` |
| NAS disk | Approximately 1.9 TiB NTFS3 in the original setup; public configuration uses `/mnt/nas` |
| Remote access | Tailscale, SSH, private LAN and internal TLS |
| Host automation | systemd services and timers, Bash and Python 3 |

### Example network and storage parameters

| Setting | Example value |
| --- | --- |
| HomeLab hostname | `homelab-node` |
| LAN address / gateway | `192.168.50.10/24` / `192.168.50.1` |
| HomeLab / VPS Tailscale addresses | `100.64.0.10` / `100.64.0.20` |
| VPS public address | `203.0.113.10` (documentation-only address) |
| Internal DNS domains | `lab.example` or `home.arpa` |
| Uptime Kuma bridge | `172.21.0.1`, subnet `172.21.0.0/16` |
| cAdvisor bridge | `172.22.0.1`, subnet `172.22.0.0/16` |
| NAS mount | `/mnt/nas` |
| Application data | `/mnt/homelab` |
| Backup SSH port | `4022` (reference; choose your own) |

Replace every example IP address, domain, disk identifier and network interface with your own values. The bridge addresses above follow the repository's Compose defaults, replacing the different illustrative bridge addresses used in the earlier guide. Ensure no subnet overlaps LAN, VPN, Docker or Kubernetes networks.

`$USER` and `$HOME` refer to your normal shell account, not necessarily the original user when running as root. Docker Compose can interpolate supported variables from `.env`; plain Kubernetes YAML, `/etc/fstab` and systemd mount dependencies do not automatically expand shell variables. Set actual absolute paths where required.

Suggested host storage layout:

```text
/mnt/homelab/
├── docker/
├── kubernetes/
│   ├── monitoring/
│   ├── logging/
│   └── persistent-volumes/
├── backups/
├── databases/
├── projects/
├── registry/
└── virtual-machines/

/mnt/nas/
├── data/
├── media/
└── homelab-encrypted-backups/
```

Mount disks by their actual filesystem UUID and verify the filesystem type, available capacity and permissions. Never format a disk merely to match this example. Configure Docker's `RequiresMountsFor=` dependency where needed so services do not accidentally write into an unmounted directory on the root disk.

## Repository structure

```text
HomeLab/
├── README.md
├── README.tr.md
├── LICENSE
├── SECURITY.md
├── .github/workflows/validate.yml
├── docs/                         # Installation, automation and review notes
├── docker/
│   ├── adguardhome/
│   ├── cadvisor/
│   ├── jellyfin/                 # Standalone reference example
│   ├── nas-mediasrv/             # Combined Samba + Jellyfin export
│   └── uptime-kuma/
├── kubernetes/
│   ├── helm/                     # Traefik, cert-manager, Headlamp, monitoring
│   ├── manifests/                # Services, ingress, Homepage, storage, TLS
│   ├── monitoring/               # ScrapeConfig, ServiceMonitor, alerts, proxy
│   └── logging/                  # Loki, Alloy, network policies, alerts
├── grafana/dashboards/           # Seven custom dashboards
├── scripts/host/                 # Docker, logging and media collectors
├── systemd/                      # Host monitoring units
├── review-only/                  # Disabled backup and migration sources
└── tools/validate.py
```

Each module can be reviewed independently. Do not recursively apply the Kubernetes tree or run every Compose project at once. Some files represent alternative domains or alternative installation methods.

## Installation and configuration

### 1. Prepare the host

Install a supported Linux distribution, Docker Engine and Compose plugin, K3s and Helm using the [upstream documentation](#license-and-references). Configure static networking, a local DNS resolver, time synchronization, firewall rules and Tailscale before deploying applications.

Run these checks on the target Linux host:

```bash
lsblk -f
findmnt /mnt/homelab
findmnt /mnt/nas
df -hT
free -h
ip -br addr
docker version
docker compose version
systemctl --failed --no-pager
tailscale status
kubectl get nodes -o wide
helm list -A
```

The examples assume access to the intended Kubernetes context and Docker daemon. Use `sudo` only where required by your installation. Docker daemon access is highly privileged. On a fresh host, configure the local-path provisioner to place persistent storage on the intended mounted disk, not the OS disk.

### 2. Docker services

| Module | Function | Reference access |
| --- | --- | --- |
| [NAS / media](docker/nas-mediasrv/) | Samba shares and LinuxServer Jellyfin | SMB TCP 139/445, Jellyfin TCP 8096 |
| [Standalone Jellyfin](docker/jellyfin/) | Alternative official-image installation | TCP 8096, selected bind IP |
| [AdGuard Home](docker/adguardhome/) | Local DNS and filtering | TCP/UDP 53; local admin mapping `127.0.0.1:3001` |
| [cAdvisor](docker/cadvisor/) | Container resource metrics | Host TCP 8085, container TCP 8080 |
| [Uptime Kuma](docker/uptime-kuma/) | Availability and TLS monitoring | Host TCP 3002, container TCP 3001 |

For each selected project, open its directory, copy the local environment example if `.env` does not already exist, and edit it before starting the service:

```bash
# Run inside the selected Docker module.
if [ ! -e .env ]; then
    (umask 077; cp .env.example .env)
fi
chmod 600 .env
# Edit .env locally; verify mounts, privileges, ports and subnets.
docker compose config --quiet
# Only after the checks above pass and all dependencies are ready:
docker compose up -d
docker compose ps
```

Do not commit `.env` or output from an expanded Compose configuration containing credentials. For a change to an existing deployment, preserve its actual volume mappings and update only the intended service, for example `docker compose up -d --no-deps jellyfin`.

#### Jellyfin and Samba

Choose **either** `docker/nas-mediasrv` (combined Samba + Jellyfin) **or** `docker/jellyfin` (standalone example). The two definitions use the same Jellyfin container name and port and must not run together unchanged.

For the combined module, configure `NAS_MOUNT`, `NAS_BIND_IP`, `PUID`, `PGID`, `TZ`, `SAMBA_USER`, `SAMBA_SECOND_USER` and two distinct strong passwords (`SAMBA_PASSWORD`, `SAMBA_SECOND_PASSWORD`). The passwords are mandatory local values; they are not provided in the repository. Confirm the `/mnt/nas/data` and `/mnt/nas/media` directories exist on the mounted disk before starting. The combined Jellyfin uses host networking and mounts the media directory read-only. Samba exports the data and media shares; review its user/share permissions and restrict SMB to trusted LAN or Tailscale clients.

The standalone example uses `JELLYFIN_BIND_IP` and `NAS_DATA_DIR`, with separate configuration and cache directories. Keep the correct media path and ownership for your existing library. Do not restore a LinuxServer Jellyfin configuration into an unrelated image without compatibility checks.

On first access, open `http://192.168.50.10:8096` (replace the address), create an administrator account, add Movies / TV Shows / Music libraries using container-visible paths, and select metadata preferences. A television or mobile device can connect through a compatible Jellyfin client on the LAN. For remote use, prefer authorized Tailscale access or the private TLS ingress. Do not forward Jellyfin or SMB ports to the public internet by default.

Optional GPU transcoding is provided as `docker/nas-mediasrv/compose.gpu.yaml.example`. Verify `/dev/dri`, render/video group IDs and driver compatibility before combining it with the base Compose file. Configure VA-API or the appropriate supported acceleration in Jellyfin and test playback; acceleration was not verified for a fresh deployment. IPTV is optional: add only lawfully accessible M3U streams and XMLTV guides through Live TV.

Jellyfin configuration contains accounts, databases and metadata; it requires a consistent backup. Cache is generally rebuildable, but media data needs a separate backup plan. Stop the application for a planned consistent configuration copy when appropriate. Restore into an isolated instance first.

#### AdGuard Home and cAdvisor

AdGuard Home requires TCP/UDP 53 to be available on the chosen LAN IP. Do not disable an existing resolver blindly. Its first-run setup may require a temporary loopback-only mapping for the container's setup port 3000; remove that mapping after configuration. Keep `conf/` and `work/` private and persistent.

cAdvisor is privileged, uses host cgroups and mounts sensitive host paths including the Docker socket. It has a reference limit of 1 CPU and 512 MiB on HomeLab. Configure `CADVISOR_BRIDGE_IP` and `CADVISOR_BRIDGE_SUBNET`, and align the Kubernetes monitoring endpoint. Do not expose its metrics to untrusted clients. The VPS cAdvisor configuration is a reference architecture, not a separate included VPS installer.

#### Uptime Kuma

The module uses `louislam/uptime-kuma:2`, persists `./data` at `/app/data`, and mounts `./certs` read-only. Configure `HOMELAB_LAN_IP`, `KUMA_BRIDGE_IP`, `KUMA_BRIDGE_SUBNET` and `TZ`. Place your trusted **public CA certificate** at `certs/homelab-root-ca.crt` when using the provided `NODE_EXTRA_CA_CERTS` setting; never place a CA private key there. Ensure the configured DNS resolver is reachable before deployment.

The local web port is `127.0.0.1:3002`; Kubernetes reaches the Docker bridge on port 3002. Use an SSH local tunnel or a private ingress for administration. For example, after replacing the account/address, `ssh -N -L 3002:127.0.0.1:3002 "$USER@192.168.50.10"` allows access to `http://localhost:3002` on the client. Create the initial admin account in the UI.

Create HTTP(S) monitors for your internal services and public VPS websites. Reference settings: 60-second interval, 3 retries, 30-second retry interval, 15-second timeout, up to 10 redirects, certificate validation enabled. Configure certificate expiration monitoring and a notification channel if desired; the reference installation had no notification channel configured. Create status pages with slugs `homelab` and `contabo` or adapt both the Homepage widget and dashboard settings. Use only your own site URLs; example domains are not live targets.

### 3. K3s, Helm, storage and TLS

Create the namespaces required by the selected modules (`management`, `monitoring`, `logging`, `ingress`, `cert-manager`). Verify that the intended ingress controller, CRDs and storage provisioner exist before applying resources.

| Helm release / component | Chart version used in reference | Application version | Repository values |
| --- | --- | --- | --- |
| Traefik | 43.0.0 | 3.8.0 | [values](kubernetes/helm/traefik/values.yaml) |
| cert-manager | v1.21.3 | v1.21.3 | [values](kubernetes/helm/cert-manager/values.yaml) |
| Headlamp | 0.46.0 | 0.46.0 | [values](kubernetes/helm/headlamp/values.yaml) |
| kube-prometheus-stack | 94.2.2 | 0.95.2 (operator/chart app) | [values](kubernetes/helm/prometheus-stack/values.yaml) |
| Loki | 21.6.5 | 3.7.11 | [values](kubernetes/logging/loki/values.yaml) |
| Alloy | 1.16.0 | 1.22.0 | [values](kubernetes/logging/alloy/values.yaml) |
| Gateway API CRDs | 1.6.301 | 1.6.3 | Reference inventory only; not an installation module |

Use the official chart repositories, check that each reference version is available and compatible with your cluster, inspect chart defaults, then render the reviewed values with `helm template` before installing. Do not install the custom Traefik on top of an existing K3s ingress controller that already owns host ports 80/443. The supplied Traefik values use these host ports; plan the ingress migration explicitly.

The [retained StorageClass](kubernetes/manifests/storage/storageclass-retain.yaml) uses `rancher.io/local-path`, `Retain`, `WaitForFirstConsumer`, and no volume expansion. It does not itself configure the provisioner's data directory, provide redundancy or impose a physical disk quota. Validate the actual storage location and backups before provisioning PVCs.

For TLS, the [ClusterIssuer](kubernetes/manifests/cert-manager/clusterissuer.yaml) refers to `homelab-intermediate-ca`. Create your own CA and load the appropriate intermediate CA certificate and key into a Kubernetes Secret in cert-manager's configured cluster-resource namespace (normally `cert-manager`). Never export or commit that Secret. Review the Certificate manifests and [TLSStore](kubernetes/manifests/traefik/tlsstore.yaml) in the `ingress` namespace. They reference `homelab-wildcard-tls` and `lab-internal-wildcard-tls`; replace DNS names and ensure every referenced Secret exists and is ready. The HTTPS ingress examples rely on the Traefik TLS configuration. Clients must trust your CA and resolve the selected DNS names to the ingress host.

Choose the desired domain variant per service and adapt its ingress resources; the `ingress-ek-*` filenames are historical names for the anonymized `lab.example` variant. Do not apply alternative or duplicate ingress definitions indiscriminately. HTTP redirect manifests reference the `redirect-https` middleware in `management`; install it after Traefik CRDs exist and confirm its cross-namespace reference works for monitoring ingress. Headlamp is a powerful Kubernetes management UI: use scoped RBAC and private access, not blanket cluster-admin tokens.

### 4. Homepage

The [Homepage module](kubernetes/manifests/homepage/) contains the exported Deployment/Service, a digest-pinned image, an init container that copies config to a writable `emptyDir`, and eight configuration files (`services.yaml`, `settings.yaml`, `widgets.yaml`, `bookmarks.yaml`, `docker.yaml`, `kubernetes.yaml`, `custom.css`, `custom.js`). It includes the dark theme and custom PromQL-based cards for system resources, services, infrastructure and VPS monitoring.

Edit domain names, allowed hosts, service URLs, metric labels and queries for your environment. The static-card deployment does not mount the Docker socket or auto-mount a Kubernetes service account token. Add narrowly scoped permissions only if you explicitly enable API-based discovery.

For a fresh deployment, after reviewing the files, run from the repository root:

```bash
kubectl create namespace management --dry-run=client -o yaml | kubectl apply -f -
kubectl -n management create configmap homepage-config \
  --from-file=kubernetes/manifests/homepage/config \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f kubernetes/manifests/homepage/homepage.yaml
kubectl -n management rollout status deployment/homepage
```

Apply only the chosen ingress manifests after DNS and TLS are ready. Example address: `https://home.lab.example`. Backup the current ConfigMap before updates. Because the init container copies files only at pod startup, restart Homepage after applying a changed ConfigMap:

```bash
kubectl -n management rollout restart deployment/homepage
kubectl -n management rollout status deployment/homepage
kubectl -n management logs deployment/homepage --tail=50
```

If cards are stale, check the live ConfigMap, `/app/config/services.yaml`, the allowed-host list, DNS and TLS. Refresh the browser after the rollout. When a service is removed, also update its Homepage card, Kuma monitor and status-page membership; historical metrics age out according to retention.

### 5. Docker-to-Kubernetes access

Jellyfin and Uptime Kuma remain Docker services. Their Kubernetes [Jellyfin](kubernetes/manifests/jellyfin/service.yaml) and [Uptime Kuma](kubernetes/manifests/uptime-kuma/service.yaml) resources use selectorless ClusterIP Services with manually defined EndpointSlices to route to the Docker host, rather than duplicating the applications inside Kubernetes.

Before applying them, confirm that a pod can reach the chosen host IP and port. Jellyfin uses port 8096; Kuma uses service port 3001 mapped to host endpoint port 3002. Update both the Compose settings and EndpointSlice when changing the bridge IP. Add the appropriate private ingress after the service works. Example Kuma hostname: `https://status.lab.example`.

## Monitoring and dashboards

### Prometheus and Grafana

The kube-prometheus-stack values target a single-node setup and include Prometheus, Grafana, Alertmanager, Node Exporter, kube-state-metrics and K3s-appropriate monitoring choices. The reference uses Prometheus 3.16.0-distroless and Grafana 13.3.2-distroless. Base values request 30-day / 40 GB Prometheus retention, 50 GiB Prometheus storage, 5 GiB Grafana storage and 2 GiB Alertmanager storage; adapt these to your actual disk. These are capacity/retention settings, not a guarantee of disk usage or availability.

Create `grafana-admin` in `monitoring` with keys `admin-user` and `admin-password` using a secure local process. Do not embed credentials in Helm values. The provided values reference this Secret, disable anonymous access and signup, and expect HTTPS secure cookies. Configure the correct Grafana URL and datasource UIDs.

Example chart rendering (after registering the official `prometheus-community` Helm repository):

```bash
helm show chart prometheus-community/kube-prometheus-stack --version 94.2.2
helm template monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring --version 94.2.2 \
  -f kubernetes/helm/prometheus-stack/values.yaml >/dev/null
```

Install or upgrade with the reviewed chart and values only after verifying namespace, Secrets, CRDs and StorageClass. Use the same release name (`monitoring`) or update the supplied service names, selectors and labels. Verify readiness and target health instead of relying solely on the rendered YAML.

The optional [Prometheus proxy](kubernetes/monitoring/prometheus-proxy/) uses a local Prometheus listener on `127.0.0.1:9090`, an nginx sidecar on port 19091, and a service pointing to the proxy. It allows selected query, health and metrics endpoints and blocks the admin API through that service. Apply the ConfigMap and matching Helm values overlay together; the base values alone do not implement this design. Admin API access is still privileged inside the pod. The proxy is not an authentication layer: restrict access to it.

### Monitoring targets

| Source | Reference endpoint / interval |
| --- | --- |
| HomeLab Node Exporter | Via monitoring chart; textfile collector enabled with matching host path |
| HomeLab cAdvisor | Example `172.22.0.1:8085`; Service and ServiceMonitor |
| VPS Node Exporter | Example `100.64.0.20:9100`; 30 s / 10 s timeout |
| VPS cAdvisor | Example `100.64.0.20:8085`; 30 s / 15 s timeout |
| Uptime Kuma | `uptime-kuma.management.svc.cluster.local:3001/metrics`; 60 s / 15 s timeout |

Review the [monitoring manifests](kubernetes/monitoring/) and confirm the Prometheus Operator selects the `ServiceMonitor` and `ScrapeConfig` objects, including the `release: monitoring` label where applicable. For the VPS, install Node Exporter and cAdvisor separately, bind to the private Tailscale interface and authorize only the HomeLab source. The original reference used Node Exporter 1.13.1 and cAdvisor 0.61.1.

For Kuma, generate a dedicated API key in its UI. Create the referenced Secret without placing the key in shell history or a committed file (Bash example; the `monitoring` namespace must exist):

```bash
read -rs -p 'Kuma API key: ' KEY; echo
if [ -n "$KEY" ]; then
    printf '%s' "$KEY" | kubectl -n monitoring create secret generic \
      uptime-kuma-prometheus-auth --from-literal=username=prometheus \
      --from-file=api-key=/dev/stdin --dry-run=client -o yaml | \
      kubectl apply --server-side -f -
fi
unset KEY
kubectl apply -f kubernetes/monitoring/uptime-kuma/scrape-config.yaml
```

Check the actual target status and queries in Prometheus. Use `monitor_status`, `monitor_response_time` (milliseconds in the reference), `monitor_uptime_ratio`, `monitor_cert_days_remaining` and `monitor_cert_is_valid` for website and SSL monitoring. Certificate dates observed through a public CDN may differ from origin certificates.

### Grafana dashboards

<p align="center">
  <img src="docs/images/grafana.png"
       alt="HomeLab Infrastructure Dashboard"
       width="900">
</p>

Seven custom dashboard JSON files are included in [grafana/dashboards/](grafana/dashboards/):

| Dashboard | Scope |
| --- | --- |
| [Backup](grafana/dashboards/homelab-backup.json) | Restic jobs, last success, storage and integrity |
| [Central logging](grafana/dashboards/homelab-central-logging.json) | Loki logs and log queries |
| [Docker](grafana/dashboards/homelab-docker.json) | Container inventory, health, restarts and resource use |
| [Infrastructure servers](grafana/dashboards/homelab-infrastructure-servers.json) | HomeLab and VPS CPU, memory, disk, network and uptime |
| [Logging health](grafana/dashboards/homelab-logging-health.json) | Logging infrastructure, storage and collectors |
| [Media](grafana/dashboards/homelab-media.json) | Jellyfin health, FFmpeg activity and optional GPU metrics |
| [Website and SSL](grafana/dashboards/homelab-website-ssl.json) | Website availability, response time and certificates |

Import JSON through Grafana or provision dashboard ConfigMaps with the label `grafana_dashboard=1` if the sidecar is configured to select that label. Match the datasource UIDs `prometheus` and `homelab-loki`. Adjust server labels, network interfaces, mount paths, storage devices and monitoring IDs. The Docker dashboard handles the source label conflict using `exported_container` and `exported_service` for HomeLab; remote sources may retain `container` and `service`.

The Website & SSL dashboard uses reference Kuma monitor-ID ranges for HomeLab and VPS scope; edit these filters for your own inventory and exclude groups. Some panels require custom textfile metrics and will show no data until those collectors are configured. Backup dashboard/alerts require the disabled backup chain or equivalent metrics. Do not treat an empty panel as proof of a healthy system.

### Host automation

The active source directory [scripts/host/](scripts/host/) contains four collectors/bridges. The corresponding seven systemd units are in [systemd/](systemd/). Review [docs/automation.md](docs/automation.md) for exact installation paths, required directories and service checks.

| Script | Purpose |
| --- | --- |
| `docker-health-metrics.py` | Read-only container inventory, state, health, restart counts; `docker_health.prom` |
| `homelab-docker-log-bridge.py` | Docker log streaming, per-container cursor state and rotation |
| `homelab-logging-metrics.sh` | Logging infrastructure metrics; `homelab_logging.prom` |
| `media-metrics.sh` | Jellyfin health, FFmpeg and optional GPU metrics; `homelab_media.prom` |

The HomeLab textfile directory is `/var/lib/node_exporter/textfile_collector`; the reference VPS uses `/var/lib/prometheus/node-exporter`. Match Node Exporter's `--collector.textfile.directory` to the actual mounted path. For logging metrics, create the local `loki-storage-path.conf` with the correct storage directory as described in the automation guide. The media collector probes `127.0.0.1:8096/health` and a reference GPU sysfs path; adjust them if your deployment differs. Test each unit before enabling its timer. These collectors are not automatic repair tools.

## Centralized logging

The reference uses single-binary Loki with filesystem-backed TSDB, a 100 GiB PVC, 720-hour (30-day) retention and rejection of samples older than 168 hours. Loki does not provide built-in access control in this configuration; keep it inside the private cluster and adapt the supplied NetworkPolicy and datasource.

Alloy is used to collect Kubernetes pod logs, journald and HomeLab Docker bridge logs. The repository includes base and journal/Docker values overlays, but the complete live collector pipeline is **not included**. Supply and review your Alloy source, processing and Loki write configuration before deploying. Ensure the configured host mounts, permissions, cursor directory and log paths match the bridge. On a fresh installation, review Loki's schema start date and do not rewrite historical schema configuration casually.

The Docker log bridge uses `/mnt/homelab/kubernetes/logging/docker-logs` and `/mnt/homelab/kubernetes/logging/docker-bridge/state`. It maintains per-container cursors and uses bounded rotation (reference 10 MiB × 4); exactly-once delivery is not guaranteed. Keep log and state files private.

| Layer | Reference retention / rotation |
| --- | --- |
| HomeLab journald | 7 days / 1 GiB |
| K3s container logs | 10 MiB × 5 |
| Main NAS Compose | Docker `json-file`, 20m × 5 |
| Separate HomeLab Compose modules | Docker `json-file`, 10m × 3 |
| Loki | 30 days, subject to disk and compaction settings |
| VPS Docker | `json-file`, 20m × 3; `live-restore` enabled in the reference |
| VPS journald | Persistent, up to 365 days; 30G max use, 30G keep free, 7-day max file age |
| VPS rsyslog / Fail2ban | Weekly rotation, 52 copies / maxage 365, compression |

These are reference policies, not all applied automatically by the repository. Disk limits may shorten retention. Docker log rotation is size-based and does not guarantee a year's history. VPS logs are managed locally; do not assume they are all forwarded to Loki.

## VPS operations

The original VPS runs multiple Docker Compose application projects, Nginx reverse proxy and Certbot. The architecture works with other Linux VPS providers. Keep public web traffic on the intended reverse proxy, and expose management/exporter endpoints only through authorized private access.

Reference practices:

- Keep app, database, reverse-proxy and security override files under a dedicated project root such as `/home/docker`; never copy customer project source or credentials into this repository.
- Validate effective Compose configurations across the relevant override variants before changes. Add service-specific health checks; for PHP-FPM ensure the entrypoint, actual binary and Supervisor configuration agree, and test FastCGI and database readiness.
- Validate the Nginx configuration before reload. Configure ACME webroot and matching mounts for Certbot, pin tested image versions/digests, and reload Nginx only after successful renewal and a certificate change.
- The reference renewal job checked active certificates from `nginx -T`, used `flock` to prevent overlap and ran at 04:00 and 16:00 server time with up to 30 minutes randomized delay. Certbot 5.10.0 was used in the reference. The VPS renewal script and customer Nginx configuration are not shipped as a deployable module here.

For an existing VPS, inspect `docker compose config --quiet`, `docker ps`, `nginx -t` through the relevant container, certificate expiration, systemd timers and the renewal logs. Keep the firewall and SSH policy independent of application deployments.

## Backup and recovery

> **Do not execute or enable anything in `review-only/`.** Backup scripts intentionally exit before performing operations; backup units use `.disabled` extensions. They are source references, not a supported installation. They require environment-specific configuration, restricted remote SSH helpers, database/config exports, LUKS and filesystem identifiers, exclusion files, retention settings and restore testing. Never remove the guards simply to make the examples run.

### Remote pull backup design

The reference HomeLab pulls VPS project files, database exports and configuration over SSH into encrypted LUKS staging, then stores snapshots in a local Restic repository. Database and TLS/config backups are separate from project-file synchronization. Use a dedicated restricted read-only backup identity and strict SSH host-key verification. Secrets, private SSH keys, Restic passwords and encryption material remain outside Git.

Reference storage: `/mnt/homelab/backups/contabo/{repository,staging,logs,config}`. Backup scripts were installed under `/usr/local/libexec/homelab-backup` and used keys in `/etc/homelab/keys`. These paths describe the original design; no credentials or complete remote implementation are supplied.

Weekly flow: mount/UUID verification → Restic preflight → rsync dry-run → safety checks → incremental pull → snapshot → retention/cleanup → metrics → unmount/close encrypted staging.

The original project transfer used `rsync -aH`, numeric IDs, `--delete-delay`, `--delete-excluded`, a maximum of 500 deletions, a minimum inventory of 300,000 files, at least 10 GiB free space, a 5000 KiB/s bandwidth limit, 120-second inactivity timeout and 6-hour total transfer limit. These are workload-specific guardrails, **not defaults suitable for every server**. Exclusion changes can delete staged files. Keep deletion safeguards, verify the source/destination and use isolated tests before enabling any cleanup. If rsync reports code 23, inspect permission errors and grant only the minimum required read access rather than broad write permissions.

### Monitoring backup design

The reference job creates Prometheus TSDB snapshots, consistent Grafana and Uptime Kuma SQLite backups, Kubernetes/Helm/ConfigMap exports, host monitoring configuration and Homepage data. It encrypts archives using a GPG public key, keeps SHA256 manifests and stores two encrypted copies on separate disks, with 7-day retention. Keep the GPG private key on a separate trusted management system with a secure offline recovery copy. A backup archive may contain sensitive configuration or Secrets even when encrypted; never publish it.

| Schedule (reference local time) | Job |
| --- | --- |
| Daily 03:10 | VPS daily backup |
| Daily 04:00 | Monitoring archive |
| Daily 06:00 | Backup storage metrics |
| Wednesday 05:00 | Standard repository integrity check |
| Sunday 04:00 | Weekly VPS project backup |
| First day of month 05:30 | Full repository integrity check |

The reference job used `Europe/Istanbul` scheduling; configure your own timezone and avoid resource contention. No backup timers are enabled by this repository.

### Restore and verification

For an already configured, trusted Restic repository, list snapshots and restore a selected test file into a new isolated directory. Replace the example repository/path, supply the password file locally and use your actual snapshot ID. Do not initialize or overwrite an existing repository as a test.

```bash
export RESTIC_REPOSITORY=/mnt/homelab/backups/contabo/repository
export RESTIC_PASSWORD_FILE=/etc/homelab/keys/contabo-restic.password
restic snapshots
# After selecting an existing snapshot:
read -r -p 'Snapshot ID: ' SNAPSHOT
restic ls "$SNAPSHOT"
T=$(mktemp -d /mnt/homelab/restic-restore-test.XXXXXX)
F=/mnt/homelab/backups/contabo/staging/files/example-app/docker-compose.yml
restic restore "$SNAPSHOT" --target "$T" --include "$F" --verify
test -s "$T$F" && sha256sum "$T$F"
```

For GPG archives, verify the encrypted checksum, decrypt on the trusted management computer into a protected temporary directory, inspect the archive contents before extraction, and verify its internal checksum manifest if available. Use SQLite `PRAGMA integrity_check` on isolated Grafana/Kuma database copies. Live SQLite databases may include WAL state: use a consistent online backup or stop the application before copying. Restore the matching application versions, configuration, permissions and secrets, then test before planned cutover. Keep Jellyfin media and configuration backups separately scoped; the monitoring archive is not a full NAS backup.

The reference weekly job, sample Restic Compose-file restore and two encrypted archive checksums succeeded. Full database/system restore and GPG decryption/restore were not completed in the recorded reference tests. Inclusion of the newly added Kuma API Secret in a subsequent encrypted archive also remains to be verified. A successful checksum is not proof of recoverability.

## Security and maintenance

Use a private LAN and Tailscale with narrowly scoped access. In the reference, authorized clients could access HomeLab SSH, HTTP/HTTPS, SMB and Jellyfin; HomeLab could reach VPS exporter ports 9100/8085 and ICMP over Tailscale. Backup SSH used a separate restricted connection. Do not copy these allowances blindly: grant only necessary source-to-destination flows. Docker port publishing may bypass assumptions about host firewall rules, so verify actual packet filtering.

Never publish `.env`, Kubernetes Secrets (Base64 is not encryption), kubeconfig, CA/private keys, database files, customer domains or data, SSH/GPG keys, raw logs, backup repositories, live cluster exports or cursor state. Use unique passwords; rotate any credentials previously exposed. `.gitignore` and secret scanners are safeguards, not guarantees. Review privileged containers, hostPath volumes, Secret references and third-party source provenance. See [SECURITY.md](SECURITY.md).

Routine checks on the target hosts:

```bash
systemctl --failed --no-pager
systemctl list-timers --all --no-pager
docker ps
df -h
journalctl --disk-usage
kubectl get pods -A
kubectl -n monitoring get pvc,svc,scrapeconfig
kubectl -n logging get pods,svc,pvc,networkpolicy
```

A single-node lab does not provide HA. Prefer small, targeted changes: back up configuration, validate the effective settings, test the affected module and keep a rollback path. Do not add new infrastructure solely to reproduce the reference.

## Validation and project status

From the repository root, run the static validator and a local secret scanner before committing:

```bash
python -m pip install PyYAML
python tools/validate.py
gitleaks dir . --redact
gitleaks git . --redact
git diff --cached --check
```

Use Python 3 and Bash for the validator. The Windows path compatibility fix feeds Bash script contents through stdin to `bash -n`; it does not execute scripts. Use LF line endings for Linux deployment files. The included [GitHub Actions workflow](.github/workflows/validate.yml) runs the static validator on pushes and pull requests; Gitleaks is a separate local check unless you add it to CI.

| Check | Recorded status as of 7 December 2026 |
| --- | --- |
| Public configuration package | Anonymized review v4 assembled from real exports and clearly marked examples |
| Static validation | 59 YAML, 8 JSON, 15 Bash, 9 Python — 91 checks passed locally |
| Local secret scanning | Gitleaks 8.30.1: no leaks detected in the working tree or the then-existing Git history |
| Git whitespace | Three EOF warnings identified; normalize LF and rerun before commit |
| Original infrastructure | Historical service, dashboard, scrape, health and sample backup checks succeeded |
| Fresh deployment / Helm schema / PromQL validation | Not completed for the public package |
| Alloy pipeline and backup chain | Additional local configuration and dependencies required; backup sources disabled |
| GitHub CI / public release | Not yet confirmed |
| License/provenance review | Repository GPL v3 retained; third-party obligations still require review |

The recorded results are not a live health report or a certification of security. A syntax check does not validate Kubernetes API schemas, Compose deployment behavior, Grafana queries, network connectivity or disaster recovery. Rerun checks after editing these README files. See [installation](docs/installation.md), [automation](docs/automation.md), [Turkish installation notes](docs/tr/kurulum.md) and [v4 review notes](docs/stage3-review.md) for supplementary repository details. Older review files are historical, not the current deployment specification.

## License and references

The existing repository [LICENSE](LICENSE) contains the GNU General Public License, version 3 (GPL v3). Retain applicable upstream licenses, copyright notices and attribution for any third-party material. A complete provenance/license review is still required before public release; this document does not relicense third-party components or their images.

Upstream documentation for installing and adapting individual components:

- [Docker Engine](https://docs.docker.com/engine/install/) · [Docker Compose](https://docs.docker.com/compose/)
- [K3s](https://docs.k3s.io/) · [Helm](https://helm.sh/docs/) · [Tailscale](https://tailscale.com/kb/)
- [Traefik](https://doc.traefik.io/traefik/) · [cert-manager](https://cert-manager.io/docs/) · [Headlamp](https://headlamp.dev/)
- [Homepage](https://gethomepage.dev/installation/k8s/) · [service configuration](https://gethomepage.dev/configs/services/) · [Kuma widget](https://gethomepage.dev/widgets/services/uptime-kuma/)
- [Jellyfin container installation](https://jellyfin.org/docs/general/installation/container/) · [AdGuard Home](https://github.com/AdguardTeam/AdGuardHome) · [Uptime Kuma](https://github.com/louislam/uptime-kuma)
- [Prometheus](https://prometheus.io/docs/) · [Prometheus Operator](https://prometheus-operator.dev/) · [Grafana](https://grafana.com/docs/grafana/) · [cAdvisor](https://github.com/google/cadvisor)
- [Loki](https://grafana.com/docs/loki/) · [Alloy](https://grafana.com/docs/alloy/) · [Restic](https://restic.readthedocs.io/) · [GnuPG](https://gnupg.org/documentation/)

---

Documentation v1.3 — adapted from the anonymized HomeLab & Contabo Public Edition v1.2 and the repository review v4. The version numbers describe documentation/review revisions, not a tagged software release. Built for practical self-hosting, learning and reproducible infrastructure design.

## About the Author

This project is part of my hands-on work in Linux infrastructure, DevOps automation, containerization, monitoring, and self-hosted systems.

For more information about my engineering experience, projects, and technical publications, visit my portfolio:

**https://www.kurtulusoz.com.tr/**
