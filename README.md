# devsecops-udemy

Udemy "End-to-End DevSecOps" kursunun dosyaları: Jenkins pipeline'ları, Kubernetes
manifest'leri, Falco kuralları, monitoring ayarları ve adım adım uygulama rehberi.

> Buradaki uygulamalar bilerek zafiyetlidir. Yalnızca kendi lab ortamında çalıştır.

## Nereden başlamalıyım?

| Ne yapmak istiyorsun? | Buraya bak |
|---|---|
| Jenkins'i hazırlamak | [docs/jenkins-setup.md](docs/jenkins-setup.md) |
| Falco, Talon, Prometheus, Grafana ve Loki bölümlerini uygulamak | [runtime-security-falco/RUNBOOK.md](runtime-security-falco/RUNBOOK.md) |
| Olay müdahalesi ve adli analiz senaryosu | RUNBOOK, Bölüm 6 |
| Mağazanın en yoğun saatleri senaryosu | RUNBOOK, Bölüm 7 |

## Ne nerede?

### Pipeline'lar

| Dosya | Ne yapar? | Beklenen sonuç |
|---|---|---|
| [Jenkinsfile.clean-demo-app](Jenkinsfile.clean-demo-app) | Temiz uygulamayı tarar ve deploy eder | Baştan sona geçer, onaydan sonra `prod`'a çıkar |
| [Jenkinsfile.juice-shop](Jenkinsfile.juice-shop) | Juice Shop'u aynı adımlardan geçirir | SAST adımında Quality Gate'e takılır ve durur |
| [Jenkinsfile.clean-demo-app-vulnerable](Jenkinsfile.clean-demo-app-vulnerable) | Zafiyetli sürümü yalnızca `stage`'e deploy eder | Falco bölümünün hedefi olur |

İlk iki pipeline'ın adımları:

```text
Checkout > Build & Unit Test > IaC Scan > Secret Scan > SCA > SAST > Build Image
> Container Image Scan > Push Image > Deploy Stage > DAST > Approval > Deploy Prod
```

### Klasörler

| Klasör | İçinde ne var? |
|---|---|
| [IaC/](IaC) | Jenkins agent makinesini AWS'de kuran Terraform dosyası ve açılış script'i |
| [docs/](docs) | Jenkins kurulumu |
| [k8s/](k8s) | İki uygulamanın `stage` ve `prod` manifest'leri. Pipeline'lar bunları değil, uygulama repolarındaki kopyaları kullanır |
| [runtime-security-falco/](runtime-security-falco) | Falco kuralları, Talon ayarı, saldırı script'leri ve RUNBOOK |
| [monitoring/](monitoring) | Loki, Alloy ve Prometheus ayarları, müşteri trafiği script'i |

[kubeconfig.example](kubeconfig.example), Jenkins'e yüklenecek kubeconfig dosyasının
örneğidir. Gerçek `kubeconfig` dosyasını hiçbir zaman commit'leme.

### runtime-security-falco/

| Dosya | Ne işe yarar? |
|---|---|
| [RUNBOOK.md](runtime-security-falco/RUNBOOK.md) | Slaytlarla aynı sırada, adım adım komutlar |
| [custom-rules.yaml](runtime-security-falco/custom-rules.yaml) | Kendi Falco kuralımız, kurulu Falco'ya eklenir |
| [talon-values.yaml](runtime-security-falco/talon-values.yaml) | Talon: `stage`'de saldırıya uğrayan pod'u siler |
| [falco-values.yaml](runtime-security-falco/falco-values.yaml) | Falco'yu tek dosyayla kurmak için örnek ayar. RUNBOOK bunu kullanmaz |
| [attack.sh](runtime-security-falco/attack.sh) | Saldırıyı adım adım gösterir, her adımda Enter bekler |
| [incident.sh](runtime-security-falco/incident.sh) | Senaryo 1: yedi saldırı komutunu 20 saniye arayla gönderir |
| [deploy-vulnerable.sh](runtime-security-falco/deploy-vulnerable.sh) | Jenkins yoksa zafiyetli sürümü elle deploy eder |

### monitoring/

| Dosya | Ne işe yarar? |
|---|---|
| [loki-values.yaml](monitoring/loki-values.yaml) | Logları saklayan Loki'nin kurulum ayarı |
| [config.alloy](monitoring/config.alloy) | Alloy: pod loglarını toplar, Loki'ye gönderir |
| [juice-shop-servicemonitor.yaml](monitoring/juice-shop-servicemonitor.yaml) | Prometheus'a Juice Shop'un `/metrics` adresini tanıtır |
| [traffic.sh](monitoring/traffic.sh) | Senaryo 2: 24 dakikada bir günlük müşteri trafiği üretir |

## Uygulamalar ve portlar

| Uygulama | Repo | `stage` | `prod` |
|---|---|---|---|
| Juice Shop | [rbozburun/juice-shop](https://github.com/rbozburun/juice-shop) | 30000 | 30001 |
| clean-demo-app | [rbozburun/clean-demo-app](https://github.com/rbozburun/clean-demo-app) | 30002 | 30003 |

`clean-demo-app` reposunda iki branch var: `main` temiz, `vulnerable` zafiyetli sürüm.

Falcosidekick arayüzü 30282, Grafana 30300 portundadır. Bu iki portu yalnızca kendi
IP adresine aç.
