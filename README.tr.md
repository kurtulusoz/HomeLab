![Validation](https://github.com/kurtulusoz/HomeLab/actions/workflows/validate.yml/badge.svg)
![License](https://img.shields.io/badge/License-GPLv3-blue.svg)
![Platform](https://img.shields.io/badge/Platform-Linux-orange)
![Kubernetes](https://img.shields.io/badge/Kubernetes-K3s-326CE5)
![Docker](https://img.shields.io/badge/Docker-Compose-2496ED)
![Monitoring](https://img.shields.io/badge/Monitoring-Prometheus-E6522C)

# HomeLab — Kendi Sunucunda Barındırılan Altyapı Rehberi

[English](README.md) | [Türkçe](README.tr.md)

**K3s, Docker, Prometheus, Grafana, Loki, Alloy, Homepage, Jellyfin, Samba, Uptime Kuma ve Tailscale** üzerine kurulmuş modüler bir HomeLab ve VPS altyapı referansı. Yerel servisleri, uzak sunucu izlemeyi, güvenli erişimi ve yedekleme mimarisini tek bir yönetilebilir projede bir araya getirir.

Bu repository, çalışan kişisel bir HomeLab ve Contabo VPS altyapısından türetilmiştir. Kendi donanımı ve tercih ettiği VPS sağlayıcısı ile benzer bir ortam kurmak isteyen self-hosting meraklıları, geliştiriciler ve sistem yöneticileri için hazırlanmıştır.

> **Durum — referans / inceleme sürümü.** Kaynak yapılandırmalar anonimleştirilmiş ve statik doğrulamadan geçirilmiştir. Tam otomatik bir kurulum paketi veya production-ready dağıtım değildir. Sıfırdan uçtan uca kurulum testi henüz yapılmamıştır. `review-only/` altındaki backup ve taşıma otomasyonları bilinçli olarak devre dışıdır. Her modülü kullanmadan önce inceleyin.

## İçindekiler

- [Mimari](#mimari)
- [Referans ortam](#referans-ortam)
- [Repository yapısı](#repository-yapısı)
- [Kurulum ve yapılandırma](#kurulum-ve-yapılandırma)
- [Monitoring ve dashboard'lar](#monitoring-ve-dashboardlar)
- [Merkezi log yönetimi](#merkezi-log-yönetimi)
- [VPS işletimi](#vps-işletimi)
- [Yedekleme ve kurtarma](#yedekleme-ve-kurtarma)
- [Güvenlik ve bakım](#güvenlik-ve-bakım)
- [Doğrulama ve proje durumu](#doğrulama-ve-proje-durumu)
- [Lisans ve kaynaklar](#lisans-ve-kaynaklar)

## Mimari

HomeLab, merkezi yönetim, gözlemlenebilirlik ve yedekleme sunucusudur. VPS üzerinde bağımsız Docker uygulamaları çalışır; seçilmiş monitoring endpoint'leri yalnızca özel ağdan erişilebilir. Uzak yedekleme işlemleri ayrı, kısıtlı bir SSH bağlantısı üzerinden yürütülür.

```mermaid
flowchart LR
    U[LAN / yetkili uzak istemciler]
    T[Tailscale özel ağı]
    subgraph H[HomeLab - tek node Linux sunucu]
        I[Traefik / dahili TLS]
        K[K3s / Helm]
        P[Prometheus / Grafana]
        L[Alloy / Loki]
        HP[Homepage / Headlamp]
        D[Docker servisleri]
        M[Jellyfin / Samba / AdGuard Home]
        UK[Uptime Kuma / cAdvisor]
        S[(Kalıcı diskler / NAS)]
        B[Restic / GPG backup tasarımı]
        I --> HP
        I --> P
        I --> D
        K --> P
        K --> L
        K --> HP
        D --> M
        D --> UK
        D -->|Log ve metrikler| L
        UK -->|Metrikler| P
        P --> S
        L --> S
        B --> S
    end
    subgraph V[VPS - Contabo veya başka sağlayıcı]
        N[Nginx / Certbot]
        A[Docker uygulamaları / veritabanları]
        E[Node Exporter / cAdvisor]
        N --> A
    end
    U -->|Özel LAN erişimi| I
    U --> T
    T --> I
    P -->|Tailscale üzerinden scrape| E
    UK -->|HTTPS erişilebilirlik kontrolü| N
    B -.->|Kısıtlı SSH pull| A
```

Şemadaki backup bağlantısı referans mimariyi gösterir; repository'de etkin bir kurulum otomasyonu olduğu anlamına gelmez. Tek node tasarımının amacı yüksek erişilebilirlik değil, mevcut donanımı verimli ve sade biçimde kullanmaktır.

<p align="center">
  <img src="docs/images/homelab_screen.png"
       alt="HomeLab Infrastructure Dashboard"
       width="900">
</p>

## Referans ortam

Aşağıdaki değerler geçmiş referans kurulumuna aittir; zorunlu gereksinimler veya güncel en son sürümler değildir.

| Bileşen | Referans yapılandırma |
| --- | --- |
| HomeLab | Ubuntu 26.04.1 LTS, AMD Ryzen 5 PRO 2400GE / Vega, 8 mantıksal CPU, yaklaşık 22 GiB RAM |
| VPS | AlmaLinux 9.9, 6 vCPU, yaklaşık 11,4 GiB RAM, Docker 29.4.2, SELinux enforcing |
| Kubernetes | Tek node K3s v1.37.2+k3s1 |
| Sistem depolaması | HomeLab NVMe / ext4, VPS XFS |
| Kalıcı veri diski | Yaklaşık 1,8 TiB ext4, `/mnt/homelab` |
| NAS diski | Referans ortamda yaklaşık 1,9 TiB NTFS3; public yapılandırmada `/mnt/nas` |
| Uzaktan erişim | Tailscale, SSH, özel LAN ve dahili TLS |
| Host otomasyonları | systemd servisleri ve timer'lar, Bash ve Python 3 |

### Örnek ağ ve depolama parametreleri

| Ayar | Örnek değer |
| --- | --- |
| HomeLab hostname | `homelab-node` |
| LAN adresi / gateway | `192.168.50.10/24` / `192.168.50.1` |
| HomeLab / VPS Tailscale adresleri | `100.64.0.10` / `100.64.0.20` |
| VPS public adresi | `203.0.113.10` (dokümantasyon için ayrılmış örnek adres) |
| Dahili DNS domain'leri | `lab.example` veya `home.arpa` |
| Uptime Kuma bridge | `172.21.0.1`, subnet `172.21.0.0/16` |
| cAdvisor bridge | `172.22.0.1`, subnet `172.22.0.0/16` |
| NAS mount | `/mnt/nas` |
| Uygulama verileri | `/mnt/homelab` |
| Backup SSH portu | `4022` (referans; kendi portunuzu seçin) |

Örnek IP adreslerini, domain'leri, disk kimliklerini ve network interface adlarını kendi ortamınıza göre değiştirin. Yukarıdaki bridge değerleri repository'nin Compose varsayılanlarıdır; önceki rehberdeki farklı örnek bridge adresleri yerine bunlar kullanılmıştır. LAN, VPN, Docker ve Kubernetes subnet'lerinin çakışmadığını doğrulayın.

`$USER` ve `$HOME` normal shell oturumunun kullanıcısını belirtir; root altında her zaman gerçek kullanıcıyı göstermez. Docker Compose, desteklenen `.env` değişkenlerini genişletebilir. Düz Kubernetes YAML, `/etc/fstab` ve systemd mount bağımlılıklarında shell değişkenleri otomatik genişlemez. Gereken yerlerde gerçek mutlak yolları kullanın.

Önerilen host depolama yapısı:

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

Diskleri gerçek dosya sistemi UUID'leri ile bağlayın. Dosya sistemi türünü, boş alanı ve izinleri doğrulayın. Örnekteki yapıya uymak için diski biçimlendirmeyin. Docker servislerinin bağlanmamış bir dizine yanlışlıkla root disk üzerinde veri yazmasını önlemek için gerektiğinde `RequiresMountsFor=` bağımlılığını gerçek mutlak mount yolu ile tanımlayın.

## Repository yapısı

```text
HomeLab/
├── README.md
├── README.tr.md
├── LICENSE
├── SECURITY.md
├── .github/workflows/validate.yml
├── docs/                         # Kurulum, otomasyon ve inceleme notları
├── docker/
│   ├── adguardhome/
│   ├── cadvisor/
│   ├── jellyfin/                 # Bağımsız kurulum örneği
│   ├── nas-mediasrv/             # Samba + Jellyfin kaynak yapılandırması
│   └── uptime-kuma/
├── kubernetes/
│   ├── helm/                     # Traefik, cert-manager, Headlamp, monitoring
│   ├── manifests/                # Service, ingress, Homepage, storage, TLS
│   ├── monitoring/               # ScrapeConfig, ServiceMonitor, alert, proxy
│   └── logging/                  # Loki, Alloy, NetworkPolicy, alert
├── grafana/dashboards/           # Yedi özel dashboard
├── scripts/host/                 # Docker, logging ve medya collector'ları
├── systemd/                      # Host monitoring unit'leri
├── review-only/                  # Devre dışı backup ve taşıma kaynakları
└── tools/validate.py
```

Modüller bağımsız incelenebilir. Kubernetes dizininin tamamına recursive apply uygulamayın ve bütün Compose projelerini aynı anda başlatmayın. Bazı dosyalar alternatif domain veya kurulum yöntemlerini temsil eder.

## Kurulum ve yapılandırma

### 1. Host hazırlığı

Desteklenen bir Linux dağıtımını, Docker Engine ve Compose plugin'i, K3s ve Helm'i [resmî ürün dokümantasyonlarına](#lisans-ve-kaynaklar) göre kurun. Uygulamaları başlatmadan önce statik ağ yapılandırmasını, yerel DNS'i, saat senkronizasyonunu, firewall ve Tailscale erişimini hazırlayın.

Hedef Linux sunucuda şu kontrolleri çalıştırın:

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

Örnekler doğru Kubernetes context ve Docker daemon'a erişim olduğunu varsayar. Kurulumunuz gerektiriyorsa `sudo` kullanın. Docker daemon erişimi yüksek yetki verir. Yeni bir host üzerinde local-path provisioner'ın kalıcı verileri işletim sistemi diski yerine amaçlanan bağlı diske yazmasını sağlayın.

### 2. Docker servisleri

| Modül | İşlev | Referans erişim |
| --- | --- | --- |
| [NAS / medya](docker/nas-mediasrv/) | Samba paylaşımı ve LinuxServer Jellyfin | SMB TCP 139/445, Jellyfin TCP 8096 |
| [Bağımsız Jellyfin](docker/jellyfin/) | Resmî image ile alternatif kurulum | TCP 8096, seçilen bind IP |
| [AdGuard Home](docker/adguardhome/) | Yerel DNS ve filtreleme | TCP/UDP 53; yerel yönetim `127.0.0.1:3001` |
| [cAdvisor](docker/cadvisor/) | Container kaynak metrikleri | Host TCP 8085, container TCP 8080 |
| [Uptime Kuma](docker/uptime-kuma/) | Erişilebilirlik ve TLS izleme | Host TCP 3002, container TCP 3001 |

Seçilen her proje için ilgili dizine girin. `.env` henüz yoksa örnek dosyayı kopyalayıp gerçek değerleri düzenleyin:

```bash
# Seçilen Docker modülünün dizininde çalıştırın.
if [ ! -e .env ]; then
    (umask 077; cp .env.example .env)
fi
chmod 600 .env
# .env dosyasını yerel olarak düzenleyin; mount, izin, port ve subnet kontrolü yapın.
docker compose config --quiet
# Yalnızca kontroller ve bağımlılıklar tamamlandıktan sonra:
docker compose up -d
docker compose ps
```

`.env` dosyasını veya credential içeren efektif Compose çıktısını Git'e eklemeyin. Çalışan bir kurulumu değiştirirken gerçek volume eşlemelerini koruyun ve yalnızca hedef servisi güncelleyin; örneğin `docker compose up -d --no-deps jellyfin`.

#### Jellyfin ve Samba

`docker/nas-mediasrv` (Samba + Jellyfin) **veya** `docker/jellyfin` (bağımsız örnek) seçeneklerinden birini kullanın. Her iki tanım da aynı Jellyfin container adını ve portunu kullandığından değiştirilmeden birlikte çalıştırılmamalıdır.

Birleşik modül için `NAS_MOUNT`, `NAS_BIND_IP`, `PUID`, `PGID`, `TZ`, `SAMBA_USER`, `SAMBA_SECOND_USER` ve birbirinden farklı güçlü iki parola (`SAMBA_PASSWORD`, `SAMBA_SECOND_PASSWORD`) tanımlayın. Parolalar zorunlu yerel değerlerdir; repository içinde bulunmaz. Başlatmadan önce `/mnt/nas/data` ve `/mnt/nas/media` dizinlerinin bağlı disk üzerinde mevcut olduğunu kontrol edin. Birleşik Jellyfin host network kullanır ve medya dizinini salt okunur bağlar. Samba data ve media paylaşımlarını sunar; kullanıcı/paylaşım izinlerini inceleyin ve SMB erişimini yetkili LAN veya Tailscale istemcileriyle sınırlandırın.

Bağımsız örnek `JELLYFIN_BIND_IP` ve `NAS_DATA_DIR` değişkenlerini, ayrı config ve cache dizinlerini kullanır. Mevcut kütüphanenin medya yolunu ve sahipliğini koruyun. LinuxServer Jellyfin yapılandırmasını uyumluluk kontrolü yapmadan farklı bir image ile geri yüklemeyin.

İlk erişimde `http://192.168.50.10:8096` adresini (kendi IP'nizle değiştirerek) açın, yönetici hesabı oluşturun, Movies / TV Shows / Music kütüphanelerini container içinden görülen yollarla ekleyin ve metadata tercihlerini belirleyin. TV veya mobil cihaz, uyumlu Jellyfin istemcisi ile LAN üzerinden bağlanabilir. Uzaktan erişimde yetkili Tailscale bağlantısını veya dahili TLS ingress'i tercih edin. Jellyfin ve SMB portlarını varsayılan olarak internete yönlendirmeyin.

İsteğe bağlı GPU transcoding için `docker/nas-mediasrv/compose.gpu.yaml.example` sunulmaktadır. Ana Compose ile birleştirmeden önce `/dev/dri`, render/video grup ID'leri ve sürücü uyumluluğunu kontrol edin. Jellyfin'de VA-API veya donanıma uygun hızlandırmayı yapılandırıp oynatma testi yapın; yeni kurulumda GPU hızlandırma doğrulanmış değildir. IPTV isteğe bağlıdır; Live TV üzerinden yalnızca yasal erişim hakkınız olan M3U yayınlarını ve XMLTV rehberlerini ekleyin.

Jellyfin config dizini hesap, veritabanı ve metadata içerir; tutarlı yedeği alınmalıdır. Cache genellikle yeniden üretilebilir, medya verileri ise ayrı yedekleme planı gerektirir. Gerektiğinde planlı olarak uygulamayı durdurup config kopyasını alın. Geri yüklemeyi önce izole ortamda test edin.

#### AdGuard Home ve cAdvisor

AdGuard Home için seçilen LAN IP üzerinde TCP/UDP 53 boş olmalıdır. Mevcut DNS resolver'ı körlemesine kapatmayın. İlk kurulum sırasında container'ın 3000 numaralı setup portunu geçici olarak yalnızca loopback üzerinden eşlemek gerekebilir; yapılandırma tamamlandığında bu eşlemeyi kaldırın. `conf/` ve `work/` dizinlerini kalıcı ve gizli tutun.

cAdvisor privileged çalışır, host cgroup kullanır ve Docker socket dahil hassas host yollarını bağlar. HomeLab referans limiti 1 CPU ve 512 MiB'dir. `CADVISOR_BRIDGE_IP` ve `CADVISOR_BRIDGE_SUBNET` değerleri ile Kubernetes monitoring endpoint'ini uyumlu hale getirin. Metrikleri yetkisiz istemcilere açmayın. VPS cAdvisor yapılandırması bir referans mimaridir; ayrı bir VPS kurulum paketi sunulmamaktadır.

#### Uptime Kuma

Modül `louislam/uptime-kuma:2` image'ını kullanır, `./data` dizinini `/app/data` olarak kalıcı bağlar, `./certs` dizinini salt okunur bağlar. `HOMELAB_LAN_IP`, `KUMA_BRIDGE_IP`, `KUMA_BRIDGE_SUBNET` ve `TZ` değerlerini düzenleyin. Verilen `NODE_EXTRA_CA_CERTS` ayarı kullanılacaksa güvendiğiniz **public CA sertifikasını** `certs/homelab-root-ca.crt` yoluna koyun; CA private key'i bu dizine eklemeyin. Başlatmadan önce DNS resolver'ın erişilebilir olduğunu doğrulayın.

Yerel web portu `127.0.0.1:3002` olup Kubernetes, Docker bridge üzerindeki 3002 portuna bağlanır. Yönetim için SSH yerel tüneli veya dahili ingress kullanın. Örneğin kullanıcı ve adresi değiştirdikten sonra `ssh -N -L 3002:127.0.0.1:3002 "$USER@192.168.50.10"` komutuyla istemcide `http://localhost:3002` adresine erişilebilir. İlk yönetici hesabını arayüzde oluşturun.

Dahili servisler ve VPS web siteleri için HTTP(S) monitor'ları ekleyin. Referans ayarları: 60 saniye interval, 3 retry, 30 saniye retry interval, 15 saniye timeout, en fazla 10 redirect ve açık sertifika doğrulaması. SSL expiration izlemeyi ve istenirse bildirim kanalını yapılandırın; referans sistemde bildirim kanalı tanımlanmamıştı. `homelab` ve `contabo` slug'ları ile status page oluşturun veya Homepage widget ve dashboard ayarlarını birlikte değiştirin. Yalnızca kendi site URL'lerinizi kullanın; örnek domain'ler canlı hedef değildir.

### 3. K3s, Helm, storage ve TLS

Seçilen modüllerin ihtiyaç duyduğu namespace'leri (`management`, `monitoring`, `logging`, `ingress`, `cert-manager`) oluşturun. Kaynakları uygulamadan önce ilgili ingress controller, CRD ve storage provisioner'ın hazır olduğunu doğrulayın.

| Helm release / bileşen | Referans chart sürümü | Uygulama sürümü | Repository values |
| --- | --- | --- | --- |
| Traefik | 43.0.0 | 3.8.0 | [values](kubernetes/helm/traefik/values.yaml) |
| cert-manager | v1.21.3 | v1.21.3 | [values](kubernetes/helm/cert-manager/values.yaml) |
| Headlamp | 0.46.0 | 0.46.0 | [values](kubernetes/helm/headlamp/values.yaml) |
| kube-prometheus-stack | 94.2.2 | 0.95.2 (operator/chart app) | [values](kubernetes/helm/prometheus-stack/values.yaml) |
| Loki | 21.6.5 | 3.7.11 | [values](kubernetes/logging/loki/values.yaml) |
| Alloy | 1.16.0 | 1.22.0 | [values](kubernetes/logging/alloy/values.yaml) |
| Gateway API CRD | 1.6.301 | 1.6.3 | Yalnızca referans envanter; kurulum modülü değil |

Resmî Helm chart repository'lerini kullanın. İlgili sürümlerin erişilebilir ve cluster ile uyumlu olduğunu doğrulayın, chart varsayılanlarını inceleyin ve kurulumdan önce values dosyalarını `helm template` ile render edin. Özel Traefik'i host 80/443 portlarını zaten kullanan K3s ingress controller üzerine kurmayın. Verilen Traefik values dosyası bu host portlarını kullanır; ingress geçişini planlı gerçekleştirin.

[Retain StorageClass](kubernetes/manifests/storage/storageclass-retain.yaml), `rancher.io/local-path` provisioner, `Retain`, `WaitForFirstConsumer` ve kapalı volume expansion kullanır. StorageClass tek başına provisioner veri dizinini yapılandırmaz, disk yedekliliği veya fiziksel kota sağlamaz. PVC oluşturmadan önce gerçek depolama yerini ve yedeklemeyi doğrulayın.

TLS için [ClusterIssuer](kubernetes/manifests/cert-manager/clusterissuer.yaml) içindeki `homelab-intermediate-ca` Secret referansını kullanın. Kendi CA'nızı oluşturup uygun intermediate CA sertifikası ve anahtarını cert-manager'ın cluster-resource namespace'inde (normalde `cert-manager`) yerel Secret olarak sağlayın. Bu Secret'ı export etmeyin veya Git'e eklemeyin. `ingress` namespace içindeki Certificate manifestlerini ve [TLSStore](kubernetes/manifests/traefik/tlsstore.yaml) dosyasını inceleyin. `homelab-wildcard-tls` ve `lab-internal-wildcard-tls` Secret'larına referans verirler; DNS adlarını değiştirin, her iki Secret'ın hazır olduğunu doğrulayın. HTTPS ingress örnekleri Traefik TLS yapılandırmasına bağlıdır. İstemciler CA'ya güvenmeli ve seçilen DNS adlarını ingress host adresine çözümlemelidir.

Her servis için gerekli domain varyantını seçin ve ingress manifestlerini uyarlayın. `ingress-ek-*` dosya adları anonimleştirilmiş `lab.example` varyantının tarihsel isimleridir. Alternatif veya birbiriyle çakışan ingress tanımlarının tamamını aynı anda uygulamayın. HTTP redirect manifestleri `management` namespace içindeki `redirect-https` middleware'ine referans verir. Traefik CRD'leri hazır olduktan sonra bu middleware'i kurun; monitoring ingress için namespace'ler arası referansın çalıştığını kontrol edin. Headlamp güçlü bir Kubernetes yönetim arayüzüdür: kısıtlı RBAC ve özel ağ erişimi kullanın, genel cluster-admin token vermeyin.

### 4. Homepage

[Homepage modülü](kubernetes/manifests/homepage/) gerçek kaynaktan türetilmiş Deployment/Service, digest ile sabitlenmiş image, config dosyalarını yazılabilir `emptyDir` alanına kopyalayan init container ve sekiz yapılandırma dosyası (`services.yaml`, `settings.yaml`, `widgets.yaml`, `bookmarks.yaml`, `docker.yaml`, `kubernetes.yaml`, `custom.css`, `custom.js`) içerir. Koyu tema; sistem kaynakları, servisler, altyapı ve VPS için özel PromQL kartları bulunur.

Domain, allowed hosts, servis URL'leri, metric label ve PromQL sorgularını kendi ortamınıza göre düzenleyin. Statik kartlar kullanan Deployment, Docker socket bağlamaz ve Kubernetes service account token'ını otomatik mount etmez. API tabanlı keşif gerekiyorsa yalnız gerekli yetkileri ayrıca sağlayın.

Yeni kurulumda dosyaları inceledikten sonra repository kökünde çalıştırın:

```bash
kubectl create namespace management --dry-run=client -o yaml | kubectl apply -f -
kubectl -n management create configmap homepage-config \
  --from-file=kubernetes/manifests/homepage/config \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f kubernetes/manifests/homepage/homepage.yaml
kubectl -n management rollout status deployment/homepage
```

DNS ve TLS hazır olduktan sonra yalnız seçilen ingress manifestlerini uygulayın. Örnek adres `https://home.lab.example`. Değişikliklerden önce mevcut ConfigMap yedeğini alın. Init container yapılandırmayı yalnız pod başlangıcında kopyaladığı için ConfigMap güncellemesi sonrasında Homepage'i yeniden başlatın:

```bash
kubectl -n management rollout restart deployment/homepage
kubectl -n management rollout status deployment/homepage
kubectl -n management logs deployment/homepage --tail=50
```

Eski kartlar görünüyorsa canlı ConfigMap, `/app/config/services.yaml`, allowed hosts, DNS ve TLS'i kontrol edin. Rollout sonrası tarayıcıyı yenileyin. Bir servis kaldırıldığında Homepage kartını, Kuma monitor'ını ve status page üyeliğini de güncelleyin; geçmiş metrikler retention süresine göre temizlenir.

### 5. Docker servislerine Kubernetes üzerinden erişim

Jellyfin ve Uptime Kuma Docker servisi olarak kalır. Kubernetes [Jellyfin](kubernetes/manifests/jellyfin/service.yaml) ve [Uptime Kuma](kubernetes/manifests/uptime-kuma/service.yaml) kaynakları selector içermeyen ClusterIP Service ve elle tanımlanmış EndpointSlice aracılığıyla Docker host'a erişir; uygulamaları Kubernetes içinde ikinci kez çalıştırmaz.

Uygulamadan önce bir pod'un hedef host IP ve portuna erişebildiğini doğrulayın. Jellyfin 8096, Kuma Service 3001 ve host endpoint 3002 portunu kullanır. Bridge IP değiştiğinde Compose ve EndpointSlice değerlerini birlikte güncelleyin. Service erişimi doğrulandıktan sonra seçilen dahili ingress'i ekleyin. Kuma örnek adresi: `https://status.lab.example`.

## Monitoring ve dashboard'lar

### Prometheus ve Grafana

kube-prometheus-stack values dosyası tek node ortamına göre düzenlenmiştir; Prometheus, Grafana, Alertmanager, Node Exporter, kube-state-metrics ve K3s'e uygun monitoring seçimlerini içerir. Referansta Prometheus 3.16.0-distroless ve Grafana 13.3.2-distroless kullanılmıştır. Ana values dosyasında 30 gün / 40 GB Prometheus retention, 50 GiB Prometheus, 5 GiB Grafana ve 2 GiB Alertmanager depolaması tanımlıdır. Gerçek disk kapasitenize göre değiştirin. Bunlar kapasite/retention ayarlarıdır; disk kullanımı veya erişilebilirlik garantisi değildir.

`monitoring` namespace içinde `grafana-admin` Secret'ını `admin-user` ve `admin-password` anahtarları ile güvenli yerel yöntemle oluşturun. Credential değerlerini Helm values içine yazmayın. Verilen values bu Secret'a referans verir, anonim erişimi ve kayıt olmayı kapatır, HTTPS secure cookie bekler. Grafana URL ve datasource UID değerlerini uyarlayın.

Örnek chart render kontrolü (resmî `prometheus-community` Helm repository'si tanımlandıktan sonra):

```bash
helm show chart prometheus-community/kube-prometheus-stack --version 94.2.2
helm template monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring --version 94.2.2 \
  -f kubernetes/helm/prometheus-stack/values.yaml >/dev/null
```

Namespace, Secret, CRD ve StorageClass doğrulandıktan sonra incelenmiş chart ve values ile kurulum veya upgrade yapın. `monitoring` release adını koruyun veya sağlanan Service adlarını, selector'ları ve label'ları uyarlayın. Yalnızca render sonucuna güvenmeyin; readiness ve target sağlığını kontrol edin.

İsteğe bağlı [Prometheus proxy](kubernetes/monitoring/prometheus-proxy/) yapılandırması `127.0.0.1:9090` üzerinde yerel Prometheus listener, 19091 portunda nginx sidecar ve proxy'ye yönlenen Service kullanır. Seçilmiş query, health ve metrics endpoint'lerine izin verir; Service üzerinden admin API'yi engeller. ConfigMap ve ilgili Helm overlay'i birlikte uygulayın; ana values tek başına bu yapıyı sağlamaz. Pod içindeki admin API erişimi hâlâ yüksek yetkilidir. Proxy bir kimlik doğrulama katmanı değildir; ağ erişimini sınırlandırın.

### Monitoring hedefleri

| Kaynak | Referans endpoint / interval |
| --- | --- |
| HomeLab Node Exporter | Monitoring chart üzerinden, doğru host path ile textfile collector |
| HomeLab cAdvisor | Örnek `172.22.0.1:8085`; Service ve ServiceMonitor |
| VPS Node Exporter | Örnek `100.64.0.20:9100`; 30 sn / 10 sn timeout |
| VPS cAdvisor | Örnek `100.64.0.20:8085`; 30 sn / 15 sn timeout |
| Uptime Kuma | `uptime-kuma.management.svc.cluster.local:3001/metrics`; 60 sn / 15 sn timeout |

[Monitoring manifestlerini](kubernetes/monitoring/) inceleyin. Prometheus Operator'ın `ServiceMonitor` ve `ScrapeConfig` nesnelerini, gereken yerlerde `release: monitoring` label'ı ile seçtiğini doğrulayın. VPS üzerinde Node Exporter ve cAdvisor'ı ayrı kurup özel Tailscale interface'ine bind edin; yalnız HomeLab kaynak adresine izin verin. Referansta Node Exporter 1.13.1 ve cAdvisor 0.61.1 kullanılmıştır.

Kuma arayüzünden monitoring için ayrı API key üretin. Anahtarı shell geçmişine veya Git'e eklenen bir dosyaya yazmadan ilgili Secret'ı oluşturun (Bash örneği; `monitoring` namespace mevcut olmalıdır):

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

Prometheus üzerinden gerçek target durumunu ve sorguları kontrol edin. Website ve SSL izleme için `monitor_status`, `monitor_response_time` (referansta milisaniye), `monitor_uptime_ratio`, `monitor_cert_days_remaining` ve `monitor_cert_is_valid` metriklerini kullanın. CDN üzerinden görülen public sertifika tarihleri origin sertifikalarından farklı olabilir.

### Grafana dashboard'ları

<p align="center">
  <img src="docs/images/grafana.png"
       alt="HomeLab Infrastructure Dashboard"
       width="900">
</p>

[Grafana dashboard dizininde](grafana/dashboards/) yedi özel JSON dosyası bulunur:

| Dashboard | Kapsam |
| --- | --- |
| [Backup](grafana/dashboards/homelab-backup.json) | Restic görevleri, son başarı, depolama ve bütünlük |
| [Central logging](grafana/dashboards/homelab-central-logging.json) | Loki logları ve log sorguları |
| [Docker](grafana/dashboards/homelab-docker.json) | Container envanteri, sağlık, restart ve kaynak kullanımı |
| [Infrastructure servers](grafana/dashboards/homelab-infrastructure-servers.json) | HomeLab ve VPS CPU, RAM, disk, network ve uptime |
| [Logging health](grafana/dashboards/homelab-logging-health.json) | Log altyapısı, depolama ve collector'lar |
| [Media](grafana/dashboards/homelab-media.json) | Jellyfin sağlık durumu, FFmpeg ve isteğe bağlı GPU |
| [Website and SSL](grafana/dashboards/homelab-website-ssl.json) | Website erişilebilirliği, response time ve sertifikalar |

JSON dosyalarını Grafana üzerinden içe aktarın veya sidecar bu etiketi seçiyorsa `grafana_dashboard=1` label'ı ile ConfigMap olarak provision edin. Datasource UID'leri `prometheus` ve `homelab-loki` ile eşleşmelidir. Server label, network interface, mount, disk aygıtı ve monitor ID değerlerini uyarlayın. Docker dashboard, HomeLab'deki label çakışmalarını `exported_container` ve `exported_service` ile normalize eder; uzak kaynaklarda `container` ve `service` alanları korunabilir.

Website & SSL dashboard'unda HomeLab ve VPS kapsamı referans Kuma monitor ID aralıklarına bağlıdır; bunları kendi envanterinize göre değiştirip grupları hariç tutun. Bazı paneller özel textfile metriklerine bağlıdır ve collector kurulmadan veri göstermeyecektir. Backup dashboard ve alert'leri devre dışı backup zincirine veya eşdeğer metriklere ihtiyaç duyar. Boş panel sağlıklı sistem anlamına gelmez.

### Host otomasyonları

Aktif kaynak dizini [scripts/host/](scripts/host/) dört collector/bridge içerir. Karşılık gelen yedi systemd unit [systemd/](systemd/) dizinindedir. Kurulum yolları, gerekli dizinler ve servis kontrolleri için [docs/automation.md](docs/automation.md) dosyasını inceleyin.

| Script | İşlev |
| --- | --- |
| `docker-health-metrics.py` | Salt okunur container envanteri, durum, healthcheck ve restart; `docker_health.prom` |
| `homelab-docker-log-bridge.py` | Docker log akışı, container bazlı cursor ve rotasyon |
| `homelab-logging-metrics.sh` | Logging altyapısı metrikleri; `homelab_logging.prom` |
| `media-metrics.sh` | Jellyfin sağlık, FFmpeg ve isteğe bağlı GPU metrikleri; `homelab_media.prom` |

HomeLab textfile dizini `/var/lib/node_exporter/textfile_collector`, referans VPS dizini `/var/lib/prometheus/node-exporter` şeklindedir. Node Exporter `--collector.textfile.directory` ayarını gerçek mount yolu ile eşleştirin. Logging metrics için otomasyon rehberinde belirtildiği gibi gerçek Loki storage dizinini içeren yerel `loki-storage-path.conf` dosyasını oluşturun. Media collector `127.0.0.1:8096/health` ve referans GPU sysfs yolunu sorgular; kendi kurulumunuza göre uyarlayın. Her unit'i timer etkinleştirmeden önce test edin. Collector'lar otomatik onarım aracı değildir.

## Merkezi log yönetimi

Referans ortamda single-binary Loki, filesystem tabanlı TSDB, 100 GiB PVC, 720 saat (30 gün) retention ve 168 saatten eski sample'ların reddedilmesi kullanılır. Loki bu yapılandırmada kendi erişim kontrolünü sağlamaz; private cluster içinde tutun, NetworkPolicy ve datasource tanımlarını uyarlayın.

Alloy ile Kubernetes pod logları, journald ve HomeLab Docker bridge logları toplanır. Repository, ana values ve journal/Docker overlay dosyalarını içerir ancak tam canlı collector pipeline **dahil değildir**. Kurulum öncesinde Alloy source, processing ve Loki write yapılandırmasını sağlayıp inceleyin. Host mount, izinler, cursor ve log yolları bridge ile eşleşmelidir. Yeni kurulumda Loki schema başlangıç tarihini inceleyin; geçmiş schema yapılandırmasını gelişigüzel değiştirmeyin.

Docker log bridge `/mnt/homelab/kubernetes/logging/docker-logs` ve `/mnt/homelab/kubernetes/logging/docker-bridge/state` dizinlerini kullanır. Container bazlı cursor ve sınırlı rotasyon (referansta 10 MiB × 4) uygular; exactly-once teslim garantisi yoktur. Log ve state dosyalarını gizli tutun.

| Katman | Referans retention / rotasyon |
| --- | --- |
| HomeLab journald | 7 gün / 1 GiB |
| K3s container logları | 10 MiB × 5 |
| Ana NAS Compose | Docker `json-file`, 20m × 5 |
| Ayrı HomeLab Compose modülleri | Docker `json-file`, 10m × 3 |
| Loki | Disk ve compaction ayarlarına bağlı 30 gün |
| VPS Docker | `json-file`, 20m × 3; referansta `live-restore` açık |
| VPS journald | Kalıcı, en fazla 365 gün; 30G max use, 30G keep free, 7 gün max file age |
| VPS rsyslog / Fail2ban | Haftalık rotasyon, 52 kopya / maxage 365, sıkıştırma |

Bunlar referans politikalardır; repository tamamını otomatik uygulamaz. Disk limitleri retention süresini kısaltabilir. Docker log rotasyonu boyut bazlıdır ve bir yıllık log garantisi vermez. VPS logları yerel yönetilir; tamamının Loki'ye aktarıldığı varsayılmamalıdır.

## VPS işletimi

Referans VPS üzerinde Docker Compose uygulama projeleri, Nginx reverse proxy ve Certbot çalışmaktadır. Mimari diğer Linux VPS sağlayıcılarına da uyarlanabilir. Public web trafiğini ilgili reverse proxy üzerinde tutun; yönetim ve exporter endpoint'lerini yalnız yetkili özel bağlantıya açın.

Referans uygulamalar:

- Uygulama, veritabanı, reverse proxy ve security override dosyalarını `/home/docker` gibi ayrı bir proje kökü altında yönetin. Müşteri kaynak kodlarını veya credential değerlerini bu repository'ye kopyalamayın.
- Değişiklikten önce ilgili tüm override varyantlarının efektif Compose yapılandırmasını doğrulayın. Servise özel healthcheck kullanın; PHP-FPM için gerçek binary, entrypoint ve Supervisor komutunun uyumunu kontrol edip FastCGI ve veritabanı readiness testi yapın.
- Nginx reload öncesi yapılandırmayı doğrulayın. Certbot için doğru ACME webroot ve mount'ları kullanın, test edilen image sürümü/digest'i sabitleyin. Başarılı yenileme ve sertifika değişiminden sonra Nginx'i yeniden yükleyin.
- Referans SSL renewal job, aktif sertifikaları `nginx -T` ile belirler, `flock` ile eşzamanlı çalışmayı engeller, sunucu saatine göre 04:00 ve 16:00'da en fazla 30 dakika randomized delay ile çalışır. Referansta Certbot 5.10.0 kullanılmıştır. VPS renewal scripti ve müşteri Nginx yapılandırmaları burada çalıştırılabilir modül olarak sunulmamaktadır.

Mevcut VPS üzerinde `docker compose config --quiet`, `docker ps`, ilgili container üzerinden `nginx -t`, sertifika süreleri, systemd timer ve renewal loglarını kontrol edin. Firewall ve SSH erişim politikalarını uygulama deployment'larından bağımsız yönetin.

## Yedekleme ve kurtarma

> **`review-only/` içindeki hiçbir otomasyonu çalıştırmayın veya etkinleştirmeyin.** Backup scriptleri işlem yapmadan çıkacak şekilde düzenlenmiş, unit dosyaları `.disabled` uzantısıyla saklanmıştır. Bunlar kaynak referansıdır; desteklenen bir kurulum değildir. Yerel yapılandırma, kısıtlı uzak SSH yardımcıları, DB/config export, LUKS ve dosya sistemi kimlikleri, exclusion dosyaları, retention ayarları ve restore testi gerektirir. Örnekleri çalıştırmak için güvenlik kontrollerini kaldırmayın.

### Uzak pull backup tasarımı

Referans HomeLab, VPS proje dosyalarını, veritabanı export'larını ve konfigürasyonları SSH üzerinden LUKS şifreli staging alanına çeker; snapshot'ları yerel Restic repository'de tutar. DB ve TLS/config backup işlemleri proje dosya senkronizasyonundan ayrıdır. Kısıtlı, salt okunur yetkili ayrı bir backup hesabı ve sıkı SSH host key doğrulaması kullanın. Secret, SSH private key, Restic parolası ve şifreleme materyali Git dışında tutulmalıdır.

Referans depolama: `/mnt/homelab/backups/contabo/{repository,staging,logs,config}`. Scriptler `/usr/local/libexec/homelab-backup` altında, anahtar dosyaları `/etc/homelab/keys` altında bulunuyordu. Bunlar referans tasarım yollarıdır; credential veya tam uzak sunucu implementasyonu sağlanmaz.

Weekly akışı: mount/UUID doğrulaması → Restic preflight → rsync dry-run → güvenlik kontrolleri → incremental pull → snapshot → retention/temizlik → metrikler → şifreli staging unmount/close.

Referans proje transferinde `rsync -aH`, numeric ID, `--delete-delay`, `--delete-excluded`, en fazla 500 silme, en az 300.000 dosyalık envanter, en az 10 GiB boş alan, 5000 KiB/s bant genişliği, 120 saniye inactivity timeout ve 6 saat toplam transfer limiti kullanılmıştır. Bunlar iş yüküne özel koruma sınırlarıdır; **her sunucu için uygun varsayılanlar değildir.** Exclusion değişikliği staging dosyalarını silebilir. Silme kontrollerini koruyun, kaynak/hedefi doğrulayın ve temizlik otomasyonunu açmadan önce izole test yapın. Rsync code 23 hatasında izin sorunlarını inceleyin; geniş yazma yetkisi yerine yalnız gerekli okuma iznini verin.

### Monitoring backup tasarımı

Referans job Prometheus TSDB snapshot, tutarlı Grafana ve Uptime Kuma SQLite backup, Kubernetes/Helm/ConfigMap export, host monitoring konfigürasyonu ve Homepage verilerini toplar. GPG public key ile şifrelenmiş arşivleri SHA256 manifestleri ile iki ayrı diskte tutar; retention 7 gündür. GPG private key'i ayrı güvenilir yönetim sisteminde, güvenli offline kurtarma kopyasıyla saklayın. Backup arşivi şifreli olsa bile Secret ve hassas yapılandırma içerebilir; yayımlamayın.

| Takvim (referans yerel saat) | Görev |
| --- | --- |
| Her gün 03:10 | VPS günlük backup |
| Her gün 04:00 | Monitoring arşivi |
| Her gün 06:00 | Backup storage metrics |
| Çarşamba 05:00 | Standart repository integrity check |
| Pazar 04:00 | Haftalık VPS proje backup |
| Ayın 1'i 05:30 | Tam repository integrity check |

Referans job `Europe/Istanbul` zaman diliminde planlanmıştır. Kendi saat diliminizi belirleyin ve kaynak çakışmalarını önleyin. Repository herhangi bir backup timer'ını etkinleştirmez.

### Restore ve doğrulama

Daha önce yapılandırılmış güvenilir bir Restic repository için snapshot listesini alın, seçilen bir test dosyasını yeni izole dizine restore edin. Örnek repository/dosya yolunu değiştirin, parola dosyasını yerel olarak sağlayın ve gerçek snapshot ID'nizi kullanın. Test amacıyla mevcut repository'yi yeniden initialize etmeyin veya üzerine yazmayın.

```bash
export RESTIC_REPOSITORY=/mnt/homelab/backups/contabo/repository
export RESTIC_PASSWORD_FILE=/etc/homelab/keys/contabo-restic.password
restic snapshots
# Mevcut bir snapshot seçtikten sonra:
read -r -p 'Snapshot ID: ' SNAPSHOT
restic ls "$SNAPSHOT"
T=$(mktemp -d /mnt/homelab/restic-restore-test.XXXXXX)
F=/mnt/homelab/backups/contabo/staging/files/example-app/docker-compose.yml
restic restore "$SNAPSHOT" --target "$T" --include "$F" --verify
test -s "$T$F" && sha256sum "$T$F"
```

GPG arşivlerinde şifreli dosya checksum'ını doğrulayın. Güvenilir yönetim bilgisayarında korumalı geçici dizine decrypt edin, çıkarmadan önce arşiv içeriğini inceleyin ve varsa iç checksum manifestini doğrulayın. İzole Grafana/Kuma DB kopyaları için SQLite `PRAGMA integrity_check` çalıştırın. Canlı SQLite DB, WAL durumu içerebilir; tutarlı online backup alın veya kopyalamadan önce uygulamayı durdurun. Eşleşen uygulama sürümü, yapılandırma, izinler ve Secret'ları geri yükleyip planlı cutover öncesi test edin. Jellyfin medya ve config backup kapsamını ayrı tutun; monitoring arşivi tam NAS yedeği değildir.

Referans weekly job, örnek Restic Compose dosyası restore testi ve iki şifreli arşivin checksum kontrolü başarılıydı. Tam DB/sistem restore ve GPG decrypt/restore kayıtlı testlerde tamamlanmamıştır. Sonradan eklenen Kuma API Secret'ının sonraki şifreli arşive dahil edildiği ayrıca doğrulanmalıdır. Checksum başarısı tek başına kurtarma garantisi değildir.

## Güvenlik ve bakım

Özel LAN ve Tailscale erişimini dar kapsamlı kurallarla kullanın. Referansta yetkili istemciler HomeLab SSH, HTTP/HTTPS, SMB ve Jellyfin servislerine erişebilir; HomeLab, VPS exporter 9100/8085 portlarına ve ICMP'ye Tailscale üzerinden bağlanabilir. Backup SSH ayrı kısıtlı bağlantı kullanır. Bu izinleri aynen kopyalamayın; yalnız gerekli kaynak-hedef akışlarına izin verin. Docker port publishing, host firewall hakkında yapılan varsayımları geçersiz kılabileceğinden gerçek paket filtreleme davranışını test edin.

`.env`, Kubernetes Secret (Base64 şifreleme değildir), kubeconfig, CA/private key, veritabanı dosyası, müşteri domain/verisi, SSH/GPG anahtarı, ham log, backup repository, canlı cluster export ve cursor state yayımlamayın. Benzersiz parolalar kullanın; daha önce ifşa edilmiş credential'ları değiştirin. `.gitignore` ve secret scanner ek koruma sağlar, garanti vermez. Privileged container, hostPath volume, Secret referansları ve üçüncü taraf kaynakların kökenini inceleyin. Ayrıntı: [SECURITY.md](SECURITY.md).

Hedef sunucularda rutin kontroller:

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

Tek node sistem HA sağlamaz. Küçük ve hedefli değişiklikleri tercih edin: config yedeği alın, efektif ayarları doğrulayın, etkilenen modülü test edin ve rollback yolu oluşturun. Sadece referans mimariyi birebir kopyalamak için yeni altyapı bileşenleri eklemeyin.

## Doğrulama ve proje durumu

Commit öncesinde repository kökünde statik validator ve yerel secret scanner çalıştırın:

```bash
python -m pip install PyYAML
python tools/validate.py
gitleaks dir . --redact
gitleaks git . --redact
git diff --cached --check
```

Validator için Python 3 ve Bash gerekir. Windows dosya yolu uyumluluk düzeltmesi Bash script içeriğini stdin üzerinden `bash -n` komutuna verir; scriptleri çalıştırmaz. Linux deployment dosyalarında LF satır sonu kullanın. Mevcut [GitHub Actions workflow](.github/workflows/validate.yml) push ve pull request durumunda statik validator'ı çalıştırır; Gitleaks, CI'a ayrıca eklenmedikçe yerel bir kontroldür.

| Kontrol | 7 Aralık 2026 kayıtlı durum |
| --- | --- |
| Public yapılandırma paketi | Gerçek export ve işaretli örneklerden anonimleştirilmiş review v4 oluşturuldu |
| Statik doğrulama | 59 YAML, 8 JSON, 15 Bash, 9 Python — 91 kontrol yerelde başarılı |
| Yerel secret taraması | Gitleaks 8.30.1: çalışma dizini ve o tarihteki Git geçmişinde leak bulunmadı |
| Git whitespace | Üç EOF uyarısı belirlendi; LF standardizasyonu ve commit öncesi yeniden kontrol gerekli |
| Referans altyapı | Geçmiş servis, dashboard, scrape, sağlık ve örnek backup kontrolleri başarılı |
| Sıfırdan kurulum / Helm schema / PromQL doğrulaması | Public paket için tamamlanmadı |
| Alloy pipeline ve backup zinciri | Ek yerel yapılandırma ve bağımlılık gerekli; backup kaynakları devre dışı |
| GitHub CI / public release | Henüz doğrulanmadı |
| Lisans/kaynak kökeni | Mevcut GPL v3 korundu; üçüncü taraf yükümlülükleri incelenmeli |

Kayıtlı sonuçlar canlı sağlık raporu veya güvenlik sertifikası değildir. Sözdizimi kontrolü Kubernetes API schema, Compose çalışma davranışı, Grafana sorguları, ağ erişimi veya disaster recovery doğrulaması değildir. README dosyaları eklendikten sonra kontrolleri tekrar çalıştırın. Ek ayrıntılar: [installation](docs/installation.md), [automation](docs/automation.md), [Türkçe kurulum notları](docs/tr/kurulum.md) ve [v4 inceleme notları](docs/stage3-review.md). Eski review dosyaları tarihsel kayıt olup güncel deployment şartnamesi değildir.

## Lisans ve kaynaklar

Repository'nin mevcut [LICENSE](LICENSE) dosyası GNU General Public License, version 3 (GPL v3) lisansını içerir. Üçüncü taraf materyaller için geçerli upstream lisansları, telif bildirimleri ve attribution bilgileri korunmalıdır. Public yayın öncesinde tam kaynak kökeni/lisans incelemesi gereklidir. Bu doküman üçüncü taraf bileşenleri veya image'larını yeniden lisanslamaz.

Bileşenlerin kurulumu ve uyarlanması için resmî ürün dokümantasyonları:

- [Docker Engine](https://docs.docker.com/engine/install/) · [Docker Compose](https://docs.docker.com/compose/)
- [K3s](https://docs.k3s.io/) · [Helm](https://helm.sh/docs/) · [Tailscale](https://tailscale.com/kb/)
- [Traefik](https://doc.traefik.io/traefik/) · [cert-manager](https://cert-manager.io/docs/) · [Headlamp](https://headlamp.dev/)
- [Homepage](https://gethomepage.dev/installation/k8s/) · [Servis yapılandırması](https://gethomepage.dev/configs/services/) · [Kuma widget](https://gethomepage.dev/widgets/services/uptime-kuma/)
- [Jellyfin container kurulumu](https://jellyfin.org/docs/general/installation/container/) · [AdGuard Home](https://github.com/AdguardTeam/AdGuardHome) · [Uptime Kuma](https://github.com/louislam/uptime-kuma)
- [Prometheus](https://prometheus.io/docs/) · [Prometheus Operator](https://prometheus-operator.dev/) · [Grafana](https://grafana.com/docs/grafana/) · [cAdvisor](https://github.com/google/cadvisor)
- [Loki](https://grafana.com/docs/loki/) · [Alloy](https://grafana.com/docs/alloy/) · [Restic](https://restic.readthedocs.io/) · [GnuPG](https://gnupg.org/documentation/)

---

Dokümantasyon v1.3 — anonimleştirilmiş HomeLab & Contabo Public Edition v1.2 ve repository review v4 temel alınarak hazırlanmıştır. Sürüm numaraları dokümantasyon/inceleme revizyonlarını ifade eder; GitHub release etiketi değildir. Pratik self-hosting, öğrenme ve yeniden üretilebilir altyapı tasarımı için hazırlanmıştır.
