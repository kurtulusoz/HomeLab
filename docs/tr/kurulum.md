# HomeLab kurulum rehberi

Bu paket gerçek kaynaklardan türetilmiş inceleme sürümüdür. Canlı kurulum testi yapılmadı.

1. Docker Engine, Compose, K3s ve Helm kur; diskleri bağla, DNS ve firewall ayarlarını doğrula.
2. Docker modüllerinin `.env.example` dosyalarını `.env` olarak kopyala. NAS için iki farklı güçlü Samba parolası, disk yolu, LAN IP ve UID/GID gir. NAS Compose ile bağımsız Jellyfin'i birlikte çalıştırma. `docker compose config --quiet` ve ardından hedef modül için `docker compose up -d` çalıştır.
3. management, monitoring, logging ve ingress namespace'lerini oluştur. Traefik, cert-manager ve Headlamp Helm değerlerini incele; mevcut K3s Traefik ile port çakışmasına dikkat et. Kendi CA ve TLS Secret'larını yerel olarak oluştur.
4. Prometheus Stack values, StorageClass ve proxy overlay'i incele. Grafana admin Secret'ını yerel oluştur. Loki ve Alloy yapılandırmalarını kendi disk ve collector ortamına göre tamamla.
5. Homepage config dizininden ConfigMap oluştur; Deployment ve seçilen Ingress'i uygula. IP ve domain değerlerini güncelle. Kuma için yerel API key Secret'ı oluştur, ScrapeConfig'i uygula.
6. Grafana'da yedi dashboard'u içe aktar; datasource UID, disk, interface ve monitor ID filtrelerini düzenle.
7. Monitoring scriptlerini ve systemd unitlerini `docs/automation.md` uyarınca tek tek test et. Backup ve rotation kaynakları bilinçli olarak devre dışıdır.

Ayrıntılı İngilizce rehber: [installation](../installation.md). Güvenlik: [SECURITY](../../SECURITY.md).
