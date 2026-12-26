# Falco ile Runtime Security: uygulama rehberi

Falco demosunun sıralı adımları. Hem SSH üzerinden demoyu yaparken izlediğim
senaryo hem de uygulama slaytlarının kaynağı. Buradaki her şey uygulamaların
gerçek davranışına göre tasarlandı (command injection ve alarmlar yerelde bir
Linux container üzerinde doğrulandı).

## Demonun hikâyesi

1. Shift-left taramalar (Terrascan, TruffleHog, Dependency-Check, SonarQube,
   Trivy, ZAP) **ne yayınladığımızı** kontrol eder. Hiçbiri container çalışmaya
   başladıktan sonra **ne yaptığını** görmez.
2. Command injection açığı olan bir uygulama deploy ediyoruz. Saldırgan tek bir
   `curl` ile uygulamaya ulaşıp container içinde komut çalıştırıyor.
3. Falco bunu yakalıyor: bir kısmını hazır kurallarıyla, kalanını tek bir özel
   kuralla.
4. Özel kural fazla geniş, normal trafikte de alarm üretiyor. Kuralı
   iyileştiriyoruz (tuning). Kurulumdan sonraki asıl iş bu döngüdür ve
   pipeline'daki SAST ve DAST bulgularını değerlendirme şeklimizle aynıdır.

## Topoloji (kursta kurduğumuz haliyle)

```
your laptop ──SSH──> Jenkins Slave (Ubuntu, docker + kubectl + kubeconfig)
                            │  kubectl -> 6443
                            ▼
                     k3s node (Ubuntu 24.04)
                     ├─ ns stage : clean-demo-app (vulnerable)  NodePort 30002
                     ├─ ns prod  : ...
                     └─ ns falco : falco + falcosidekick (DaemonSet)
```

Slave üzerinden çalışıyorum. Slave'deki kubeconfig zaten k3s node'unu
gösteriyor, bu yüzden aşağıdaki her `kubectl` komutu slave'de çalışır ve k3s
cluster'ını etkiler.

---

## Adım 0: k3s node'unda ön kontrol (driver hazır mı?)

k3s node'una SSH ile bağlan (veya slave üzerinden çalıştır) ve eBPF driver'ının
hiçbir şey derlemeden çalışacağını doğrula:

```bash
uname -r                     # expect 6.x on Ubuntu 24.04 (>= 5.8 is enough)
ls /sys/kernel/btf/vmlinux   # must exist -> modern_ebpf is good to go
```

**Ekran görüntüsü:** kernel sürümü ve BTF dosyasının var olduğu.

## Adım 1: Falco'yu kur (Helm)

Helm, kubeconfig'in olduğu yerde çalışır (slave uygundur):

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update
helm install falco falcosecurity/falco \
  --namespace falco --create-namespace \
  -f falco-values.yaml
```

`falco-values.yaml` (bu klasörde) k3s'te önemli olan üç şeyi ayarlar:
`driver.kind=modern_ebpf`, **k3s'in containerd socket'i**
(`/run/k3s/containerd/containerd.sock`, k3s'te en sık takılınan nokta) ve özel
kuralımız.

Çalıştığını ve driver'ın yüklendiğini doğrula:

```bash
kubectl -n falco get pods
kubectl -n falco logs -l app.kubernetes.io/name=falco | grep -i "driver\|falco initialized\|rules"
```

**Ekran görüntüsü:** Falco pod'u `Running`, logda modern_ebpf probe'unu ve
"rules loaded" ifadesini gösteren satır.

## Adım 2: Zafiyetli uygulamayı deploy et

`clean-demo-app-vulnerable` Jenkins job'ını çalıştır
(`Jenkinsfile.clean-demo-app-vulnerable`, kurulumu `docs/jenkins-setup.md`
içinde). Job, `vulnerable` branch'ini çeker, SAST'ı yalnızca rapor modunda
çalıştırır, imajı build edip push'lar ve `stage`'e deploy eder.

Sonra sonucu kontrol et:

```bash
kubectl -n stage rollout status deployment/clean-demo-app
kubectl -n stage get svc clean-demo-app    # note the NodePort (30002)
```

Bu sürüm, `stage`'deki temiz sürümün yerine geçer. Demo sırasında
`clean-demo-app` job'ını çalıştırma: temiz imajı geri getirir.

Jenkins yoksa `deploy-vulnerable.sh` aynı build ve deploy işlemini elle yapar
(SAST olmadan).

**Ekran görüntüsü:** deployment tamamlanmış, servis NodePort 30002'de.

## Adım 3: Falco'yu izle

Bunu demo boyunca ayrı bir terminalde açık bırak:

```bash
kubectl -n falco logs -l app.kubernetes.io/name=falco -f
```

## Adım 4: curl ile saldır

Slave'den çalıştır (security group NodePort'a izin veriyorsa kendi
bilgisayarından da olur). `attack.sh` bunları tek tek çalıştırır:

```bash
NODE=<k3s-node-ip>
curl "http://$NODE:30002/api/ping?host=8.8.8.8"          # benign
curl "http://$NODE:30002/api/ping?host=8.8.8.8;id"       # injection -> runs id
curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"
curl "http://$NODE:30002/api/ping?host=;sh%20-c%20id"
```

Beklenen alarmlar:

| curl | Tetiklenen kural | Kaynak |
|---|---|---|
| `;cat /etc/shadow` | **Read sensitive file untrusted** | Falco'nun hazır kuralı |
| `;id` / `;sh -c id` | **Shell spawned by web app** | özel kuralımız |
| zararsız `host=8.8.8.8` | **Shell spawned by web app** (false positive!) | özel kuralımız |

Zararsız istek de özel kuralı tetikler, çünkü uygulama `ping` komutunu zaten bir
shell üzerinden çalıştırıyor. Bu bilinçli bir seçim, Adım 6'ya zemin hazırlıyor.

**Ekran görüntüsü:** Falco logunda bir `Read sensitive file untrusted` ve bir
`Shell spawned by web app` alarmı; pod, namespace ve image alanları dolu.

## Adım 5: Bir alarmı alan alan oku

Bir alarm satırı seç ve kuralla eşleştir ("Falco Rule Anatomy" ve "Conditions &
Fields" slaytlarına bağlanır). Şu alanları göster: `k8s.ns.name=stage`,
`k8s.pod.name=...`, `proc.cmdline`, `container.image.repository`.

## Adım 6: False positive'i düzelt

Zararsız ping kuralımızı tetikliyor. Çözüm kuralı silmek DEĞİL, tek meşru durum
için dar bir istisna eklemek. `custom-rules.yaml` içinde kuralı, yalnızca `ping`
çalıştıran shell'e izin verecek şekilde genişlet ve yeniden uygula:

```bash
helm upgrade falco falcosecurity/falco -n falco -f falco-values.yaml
```

Sonra Adım 4'ü tekrarla: zararsız ping artık sessiz, injection hâlâ alarm
üretiyor. SAST/DAST bulgularında yaptığımız değerlendirmenin aynısı: gerçek
sinyali tut, gürültüyü at.

**Ekran görüntüsü:** zararsız istek alarm üretmiyor, injection hâlâ üretiyor.

## Adım 7: Alarmı bir yere yönlendir (Falcosidekick)

`falco-values.yaml`, Falcosidekick'i ve web arayüzünü açar. Arayüzdeki alarm
akışını göster; istersen bir Slack webhook'u ekle, alarm bir kanala anında
düşsün. Bu adım Monitoring/Grafana bölümüne geçiş köprüsüdür.

**Ekran görüntüsü:** Falcosidekick web arayüzünde alarmlar; (isteğe bağlı) Slack
mesajı.

## Sonraki bölümlerin dosyaları

Bu demodan sonraki slaytlar aşağıdaki dosyaları kullanır. Kurulum komutu her
dosyanın başında yazılıdır.

| Dosya | Ne için? |
|---|---|
| `runtime-security-falco/talon-values.yaml` | Falco Talon: saldırıya uğrayan pod'u siler, yalnızca `stage` |
| `monitoring/loki-values.yaml` | Loki: tek pod, loglar kalıcı değil |
| `monitoring/config.alloy` | Grafana Alloy: `stage`, `prod` ve `falco` loglarını toplar |

## Temizlik

```bash
helm uninstall falco -n falco
kubectl delete ns falco
kubectl -n stage delete deployment,service clean-demo-app
```

---

## Eklenecek yeni slaytlar (Falco bölümü, mevcut 153. slayttan sonra)

Mevcut 139-153 arası slaytlar teoriyi iyi anlatıyor. Bunlar uygulama kısmını
ekler:

| # | Slayt | Kaynağı |
|---|---|---|
| A | Falco Demo: plan (yukarıdaki topoloji şeması) | bu rehber |
| B | Falco'yu k3s'e kur (Helm + containerd socket sorunu) | Adım 0-1 |
| C | Zafiyetli uygulamayı deploy et (command injection hatırlatması) | Adım 2 |
| D | curl ile saldır: hazır kurallar /etc/shadow okumasını yakalar | Adım 3-4 |
| E | Özel kural yaz: enjekte edilen shell'i yakala | Adım 4-5 + custom-rules.yaml |
| F | False positive'i düzelt (zararsız ping) | Adım 6 |
| G | Alarmları Falcosidekick ile yönlendir | Adım 7 |
| H | Detection ≠ Prevention / kapanış | - |

E slaytı mevcut sunumun açık bıraktığı döngüyü kapatır: 150. slaytın notu henüz
var olmayan bir "Write a Custom Rule" slaytına işaret ediyor, 151. slaytın
başlığı ise arkasında bir demo olmadan "Fields we used today". O demo bu
slaytlardır.
