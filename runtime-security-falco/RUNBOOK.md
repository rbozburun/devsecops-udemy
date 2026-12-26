# Falco ile Runtime Security: uygulama rehberi

Slaytlardaki uygulama adımlarının sıralı hali. Her adımın başlığında, anlattığı
slaytın adı yazar.

**Aksi yazmıyorsa bütün komutlar K3s node'unda, `root` kullanıcısıyla
çalıştırılır.**

## Demonun hikâyesi

1. Pipeline'daki taramalar (Terrascan, TruffleHog, Dependency-Check, SonarQube,
   Trivy, ZAP) **ne yayınladığımızı** kontrol eder. Hiçbiri container çalışmaya
   başladıktan sonra **ne yaptığını** görmez.
2. Command injection açığı olan bir uygulama deploy ediyoruz. Saldırgan tek bir
   `curl` ile container içinde komut çalıştırıyor.
3. Falco bunu yakalıyor, Falcosidekick e-posta gönderiyor, Falco Talon pod'u
   siliyor.
4. Prometheus, Loki ve Grafana ile olayı adım adım inceliyoruz. Aynı araçlarla
   bir mağazanın en yoğun saatlerini de buluyoruz.

## Ortam (Lab Setup: Falco on K3s)

| Nerede? | Ne var? | Port |
|---|---|---|
| `stage` | juice-shop, clean-demo-app | 30000, 30002 |
| `prod` | juice-shop, clean-demo-app | 30001, 30003 |
| `falco` | Falco (DaemonSet), Falcosidekick ve arayüzü, Talon | 30282 |
| `monitoring` | Prometheus, Grafana, Loki, Alloy | 30300 |

Security group'ta 30282 ve 30300 portlarını yalnızca kendi IP adresine aç.

---

## Bölüm 1: Falco

### Adım 1: Helm'i kur (Install Helm on K3s Node)

```bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

sudo snap install helm --classic
helm version
kubectl get nodes
```

`export` yalnızca o terminalde geçerlidir. Yeni bir terminalde Helm
`localhost:8080: connection refused` hatası verirse bu satırı tekrar çalıştır.

### Adım 2: Falco chart'ını indir (Get Falco Helm Charts)

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update

helm pull falcosecurity/falco --version 9.2.2 --untar
ls falco/
ls falco/charts/
```

Sonraki `helm upgrade` komutları bu `falco/` klasörünü kullanır, hepsini aynı
dizinde çalıştır.

### Adım 3: Falco'yu kur (Install Falco with Helm)

`<ui-password>` yerine kendi parolanı yaz:

```bash
helm install falco ./falco \
  --namespace falco --create-namespace \
  --set driver.kind=modern_ebpf \
  --set tty=true \
  --set falcosidekick.enabled=true \
  --set falcosidekick.webui.enabled=true \
  --set falcosidekick.webui.service.type=NodePort \
  --set falcosidekick.webui.service.nodePort=30282 \
  --set falcosidekick.webui.user="admin:<ui-password>"
```

### Adım 4: Kurulumu doğrula (Verify the Installation)

```bash
kubectl get pods -n falco
kubectl logs -n falco -l app.kubernetes.io/name=falco -c falco
kubectl get svc -n falco
```

Bütün pod'lar `Running` olmalı. Arayüz: `http://<node-ip>:30282`

`CrashLoopBackOff` görürsen önce `kubectl describe pod` ve loglara bak. Sebep
genellikle kernel veya driver'dır: `uname -r` 5.8 veya üstü olmalı.

### Adım 5: Hazır kuralları tetikle (Trigger a Detection)

Terminal 1, alarmları izle:

```bash
kubectl logs -n falco -l app.kubernetes.io/name=falco -c falco -f
```

Terminal 2, `stage` içinde bir pod aç:

```bash
kubectl -n stage run attacker --image=alpine:3.20 -it --rm --restart=Never -- sh
```

Pod'un içinde:

```bash
cat /etc/shadow
cp /bin/busybox /tmp/bb && /tmp/bb id
wget -qO- --no-check-certificate https://kubernetes.default.svc.cluster.local
exit
```

Beklenen alarmlar (Default Rules We Triggered):

| Komut | Kural | Öncelik |
|---|---|---|
| terminal ile `sh` | Terminal shell in container | Notice |
| `cat /etc/shadow` | Read sensitive file untrusted | Warning |
| `/tmp/bb id` | Drop and execute new binary in container | Critical |
| `wget kubernetes.default...` | Contact K8S API Server From Container | Notice |

### Adım 6: Özel kural yaz (Write a Custom Rule, Load the Rule and Test)

`custom-rules.yaml` dosyasını oluştur:

```bash
cat > custom-rules.yaml <<'EOF'
customRules:
  devsecops-rules.yaml: |-
    - list: app_namespaces
      items: [stage, prod]
    - rule: Network tool in app namespace
      desc: curl, wget or nc started in stage or prod
      condition: >
        spawned_process
        and container
        and proc.name in (curl, wget, nc, ncat)
        and k8s.ns.name in (app_namespaces)
      output: >
        Network tool in %k8s.ns.name (pod=%k8s.pod.name
        command=%proc.cmdline)
      priority: CRITICAL
      tags: [devsecops, network, mitre_cmd_control]
EOF
```

Yükle:

```bash
helm upgrade falco ./falco -n falco --reuse-values -f custom-rules.yaml

kubectl rollout restart daemonset/falco -n falco
kubectl rollout status daemonset/falco -n falco
```

`--reuse-values` önceki ayarları korur. Unutursan Falcosidekick ve arayüzü
kapanır.

Test et:

```bash
kubectl -n stage run attacker --image=alpine:3.20 -it --rm --restart=Never -- sh
```

Pod'un içinde `wget -qO- http://example.com` çalıştırıp `exit` ile çık, sonra
alarmı ara:

```bash
kubectl logs -n falco -l app.kubernetes.io/name=falco -c falco --tail=-1 | grep "Network tool"
```

### Adım 7: Kritik alarmları e-posta ile al (Send Critical Alerts by Email)

`<you>` yerine kendi Gmail adresini yaz. Parola olarak Gmail uygulama şifresi
gerekir, normal hesap parolası çalışmaz.

```bash
read -rsp "Gmail app password: " SMTP_PASS; echo
kubectl -n falco create secret generic falco-smtp \
  --from-literal=SMTP_USER=<you>@gmail.com \
  --from-literal=SMTP_PASSWORD="$SMTP_PASS"
unset SMTP_PASS

helm upgrade falco ./falco -n falco --reuse-values \
  --set falcosidekick.config.existingSecret=falco-smtp \
  --set falcosidekick.config.smtp.hostport=smtp.gmail.com:587 \
  --set falcosidekick.config.smtp.from=<you>@gmail.com \
  --set falcosidekick.config.smtp.to=<you>@gmail.com \
  --set falcosidekick.config.smtp.minimumpriority=critical
```

## Bölüm 2: Zafiyetli uygulama ve saldırı

### Adım 8: Zafiyetli sürümü deploy et (Deploy the Vulnerable Build)

Jenkins'te `clean-demo-app-vulnerable` job'ını çalıştır
(`Jenkinsfile.clean-demo-app-vulnerable`, kurulumu `docs/jenkins-setup.md`
içinde). Job, `vulnerable` branch'ini SAST'tan yalnızca rapor modunda geçirir,
imajı push'lar ve `stage`'e deploy eder. Sonra kontrol et:

```bash
kubectl -n stage rollout status deployment/clean-demo-app
kubectl -n stage get svc clean-demo-app
```

- Bu imaj bilerek saldırıya açıktır. Yalnızca `stage`, asla `prod`.
- Demo sırasında `clean-demo-app` job'ını çalıştırma, temiz imajı geri getirir.
- Jenkins yoksa Jenkins slave üzerinde `deploy-vulnerable.sh` aynı işi yapar
  (SAST olmadan).

### Adım 9: Enjekte edilen shell'i yakala (Catch the Injected Shell)

Bu kuralı Adım 6'daki `custom-rules.yaml` dosyasında ilk kuralın altına, aynı
girintiyle ekle:

```yaml
    - rule: Shell spawned by web app
      desc: A shell with node as its parent in stage or prod
      condition: >
        spawned_process
        and container
        and k8s.ns.name in (app_namespaces)
        and proc.pname = node
        and proc.name in (shell_binaries)
      output: >
        Shell spawned by web app (possible command injection)
        pod=%k8s.pod.name ns=%k8s.ns.name parent=%proc.pname
        cmd=%proc.cmdline image=%container.image.repository
      priority: CRITICAL
      tags: [container, process, mitre_execution, T1059]
```

Adım 6'daki "Yükle" komutlarını tekrar çalıştır.

### Adım 10: curl ile saldır (Attack with curl)

Terminal 1:

```bash
kubectl logs -n falco -l app.kubernetes.io/name=falco -c falco -f
```

Terminal 2 (`attack.sh` aynı istekleri tek tek gönderir):

```bash
NODE=$(hostname -I | awk '{print $1}')
curl "http://$NODE:30002/api/ping?host=8.8.8.8"              # benign
curl "http://$NODE:30002/api/ping?host=8.8.8.8;id"           # injection
curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"   # sensitive file
curl "http://$NODE:30002/api/ping?host=;sh%20-c%20id"        # shell
```

| İstek | Falco alarmı | E-posta |
|---|---|---|
| `host=8.8.8.8` | Shell spawned by web app | Evet (false positive) |
| `;id` | Shell spawned by web app | Evet |
| `;cat /etc/shadow` | Shell spawned by web app + Read sensitive file untrusted | Evet (shell kuralı) |
| `;sh -c id` | Shell spawned by web app | Evet |

Normal ping de alarm üretir, çünkü uygulama `ping` komutunu bir shell üzerinden
çalıştırır.

### Adım 11: E-postayı kontrol et (From Alert to Inbox)

```bash
kubectl -n falco logs deploy/falco-falcosidekick | grep SMTP
```

`SMTP - Sent OK` satırını görmelisin.

### Ek adım: False positive'i düzelt (slaytlarda yok)

Kuralı silmek yerine tek bir normal durum için dar bir istisna ekliyoruz.
`custom-rules.yaml` içinde `Shell spawned by web app` kuralının `condition`
kısmına son satır olarak ekle:

```yaml
        and not proc.cmdline regex 'sh -c ping -c 1 [0-9A-Za-z.:-]+'
```

Yeniden yükle:

```bash
helm upgrade falco ./falco -n falco --reuse-values -f custom-rules.yaml

kubectl rollout restart daemonset/falco -n falco
kubectl rollout status daemonset/falco -n falco
```

Adım 10'u tekrarla: normal ping artık sessiz, diğer üç istek hâlâ alarm üretir.

`startswith "sh -c ping"` kullanma. Saldırı da aynı şekilde başladığı için
(`sh -c ping -c 1 8.8.8.8;id`) onu da gizler. `regex` komutun tamamına bakar,
`;` gibi bir karakter görünce istisna geçersiz olur.

## Bölüm 3: Otomatik müdahale (Falco Talon)

### Adım 12: Talon'u aç (Write a Response Rule, Turn On Falco Talon)

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
curl -fsSLO $REPO/runtime-security-falco/talon-values.yaml

helm upgrade falco ./falco -n falco --reuse-values -f talon-values.yaml

kubectl -n falco rollout status deploy/falco-talon
kubectl -n falco rollout status deploy/falco-falcosidekick
```

Eski pod'un kapanması için birkaç saniye bekle. Listede Talon olmalı:

```bash
kubectl -n falco logs deploy/falco-falcosidekick | grep "Enabled Outputs"
```

Talon varsayılan olarak bütün cluster'da pod silebilir ve Secret okuyabilir. Lab
için uygundur, gerçek ortamda yetkisini daralt.

### Adım 13: Müdahaleyi izle (Watch It Respond)

Terminal 1:

```bash
kubectl -n stage get pods -w
```

Terminal 2:

```bash
NODE=$(hostname -I | awk '{print $1}')
curl "http://$NODE:30002/api/ping?host=8.8.8.8"
curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"
kubectl -n stage exec -it deploy/clean-demo-app -- sh

kubectl get events -A | grep falco-talon:action
```

| İşlem | Sonuç |
|---|---|
| `host=8.8.8.8` | Pod çalışmaya devam eder |
| `;cat /etc/shadow` | Pod silinir, yenisi açılır. Dosya yine de okunmuş olabilir |
| `exec -it ... sh` | Pod silinir, shell bağlantın kopar |

### Kapanış: Detection Is Not Prevention

Falco saldırıyı gördü, Talon pod'u sildi, ama dosya çoktan okunmuştu. Asıl
çözümler:

| Saldırı | Önlem |
|---|---|
| `;id` | Kodda `exec` yerine `execFile` kullan |
| `cat /etc/shadow` | Container'ı root olmayan kullanıcıyla çalıştır |
| `sh -c id` | İçinde shell olmayan distroless imaj kullan |
| `wget http://example.com` | NetworkPolicy ile dışarı çıkışı kapat |

## Bölüm 4: Prometheus ve Grafana

### Adım 14: Kur (Install Prometheus & Grafana)

```bash
free -h

helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.10.0 -n monitoring --create-namespace \
  --set alertmanager.enabled=false \
  --set grafana.service.type=NodePort --set grafana.service.nodePort=30300

kubectl -n monitoring rollout status deploy/monitoring-grafana
kubectl -n monitoring get pods
```

### Adım 15: Falco'yu bağla (Connect Falco to Prometheus)

```bash
helm upgrade falco ./falco -n falco --reuse-values \
  --set falcosidekick.serviceMonitor.enabled=true \
  --set falcosidekick.serviceMonitor.additionalLabels.release=monitoring

kubectl -n falco get servicemonitor

# Grafana password (user: admin)
kubectl -n monitoring get secret monitoring-grafana \
  -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

`http://<node-ip>:30300` adresini aç, Explore ekranında çalıştır. Her satır `1`
olmalı:

```promql
up{job="falco-falcosidekick"}
```

ServiceMonitor görünmüyorsa önce Prometheus'u kur. Helm onu hata vermeden atlar.

### Adım 16: Saldırıyı grafikte gör (Chart the Attack)

```bash
NODE=$(hostname -I | awk '{print $1}')
for i in 1 2 3; do curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"; sleep 30; done
```

Grafana Explore'da:

```promql
sum by (rule) (falcosecurity_falcosidekick_falco_events_total{k8s_ns_name="stage"})
```

Pod'ların CPU ve belleği için Dashboards altında `Namespace (Pods)` ara ve
`stage`'i seç (Watch the Cluster Too).

## Bölüm 5: Loki ve Alloy

### Adım 17: Loki'yi kur (Install Loki)

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
curl -fsSLO $REPO/monitoring/loki-values.yaml

helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo update
helm install loki grafana-community/loki \
  --version 22.8.0 -n monitoring -f loki-values.yaml

kubectl -n monitoring rollout status sts/loki
```

Loglar pod'un içinde tutulur, Loki pod'u silinirse kaybolur.

### Adım 18: Alloy'u kur (Alloy Configuration, Install Alloy)

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
curl -fsSLO $REPO/monitoring/config.alloy

helm repo add grafana https://grafana.github.io/helm-charts
helm install alloy grafana/alloy --version 1.17.0 -n monitoring \
  --set controller.type=deployment --set-file alloy.configMap.content=config.alloy

kubectl -n monitoring rollout status deploy/alloy
```

Alloy `stage`, `prod` ve `falco` pod'larının loglarını toplar.

### Adım 19: Falco ve Grafana'yı bağla (Connect Falco and Grafana)

```bash
helm upgrade falco ./falco -n falco --reuse-values \
  --set falcosidekick.config.loki.hostport=http://loki.monitoring:3100

kubectl -n falco rollout status deploy/falco-falcosidekick
kubectl -n falco logs deploy/falco-falcosidekick | grep "Enabled Outputs"
```

Listede Loki olmalı. Grafana'da: Connections > Data sources > Add new data
source > Loki. URL alanına `http://loki:3100` yaz, `Save & test`'e bas.

### Adım 20: Bağlantıyı test et (Test It: One Attack)

```bash
NODE=$(hostname -I | awk '{print $1}')
curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"
```

Grafana Explore'da veri kaynağını Loki yap. Saldırgan ne çalıştırdı?

```logql
{rule="Read sensitive file untrusted", k8s_ns_name=~"stage|prod"}
```

Biz nasıl müdahale ettik?

```logql
{namespace="falco", pod_name=~"falco-talon.*"} |= "has been terminated"
```

Uygulamanın kendi logları (The App Said Nothing). `stage`'deki zafiyetli sürüm
istekleri loglamadığı için saldırıdan iz yok. `prod`'daki temiz sürüm nginx'tir,
her isteği yazar:

```logql
{namespace=~"stage|prod", pod_name=~"clean-demo-app.*"}
```

## Bölüm 6: Senaryo 1, olay müdahalesi ve adli analiz

### Adım 21: Olayı oluştur (First, Play the Attacker)

`stage`'de zafiyetli sürüm çalışıyor olmalı (Adım 8). Script 20 saniye arayla
yedi komut gönderir. Her biri kritik alarm ürettiği için birkaç e-posta gelir.

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
curl -fsSLO $REPO/runtime-security-falco/incident.sh
bash incident.sh $(hostname -I | awk '{print $1}')
```

### Adım 22: Beş soruyla incele (Case File)

Bütün sorgular Grafana Explore'da çalışır. **Options** altındaki **Type** ayarı
`Range` olmalı, yalnızca 3. sorunun ilk sorgusunda `Instant` seçilir.

**1. Ne zaman başladı?** (veri kaynağı: Prometheus) İlk basamak başlangıç, son
basamak bitiştir:

```promql
# Type: Range
sum by (rule) (falcosecurity_falcosidekick_falco_events_total{k8s_ns_name="stage"})
```

**2. Ne çalıştırdılar?** (Loki, en eski üstte) Komutları sırasıyla gösterir:

```logql
{rule="Shell spawned by web app", k8s_ns_name="stage"}
| regexp `cmd=(?P<cmd>.+) image=` | line_format `{{.cmd}}`
```

**3. Ne kadar yayıldı?** (Loki, tür: Instant) Alarmı olan pod'lar:

```logql
sum by (k8s_ns_name, k8s_pod_name, rule) (count_over_time({rule=~".+"}[1h]))
```

Dışarı bağlantı oldu mu? (tür: Range, Adım 6'daki kural gerekir)

```logql
{rule="Network tool in app namespace"}
```

**4. Nasıl müdahale ettik?** (Loki, tür: Range)

```logql
{namespace="falco", pod_name=~"falco-talon.*"} |= "has been terminated"
```

**5. Nasıl girdiler?** Kodda: `/api/ping`, kullanıcıdan geleni doğrudan shell'e
veriyor (CWE-78).

Grafana saati kendi bilgisayarına göre, Falco satırının içindeki saat UTC'ye
göredir. Raporda tek bir saat dilimi kullan.

### Adım 23: Kanıtı sakla (Save the Evidence)

Düzeltmeden önce yap. Loki'nin verisi pod silinince kaybolur.

```bash
LOKI=$(kubectl -n monitoring get svc loki -o jsonpath='{.spec.clusterIP}')
curl -sG "http://$LOKI:3100/loki/api/v1/query_range" \
  --data-urlencode 'query={k8s_ns_name="stage"}' \
  -d since=3h -d limit=5000 -o evidence.json

sha256sum evidence.json | tee evidence.sha256

kubectl -n stage get pod -l app=clean-demo-app \
  -o jsonpath='{.items[0].status.containerStatuses[0].imageID}'; echo
```

### Adım 24: Düzelt ve kanıtla (Fix It, Then Prove It)

Jenkins'te `clean-demo-app` job'ını çalıştır, temiz imajı `stage`'e geri getirir.
Sonra aynı saldırıyı tekrarla:

```bash
bash incident.sh $(hostname -I | awk '{print $1}')
```

Grafana'da son 5 dakikaya bak. İlk sorgu boş gelmeli, ikincisi saldırı
denemelerini 404 olarak göstermeli:

```logql
{rule="Shell spawned by web app", k8s_ns_name="stage"}
```

```logql
{namespace="stage", pod_name=~"clean-demo-app.*"} |= "/api/ping"
```

## Bölüm 7: Senaryo 2, mağazanın en yoğun saatleri

Mağazamız `prod`'da canlı, müşteriler alışveriş yapıyor. En yoğun saati arıyoruz.
Mağaza olarak Juice Shop'u, müşteri olarak bir script'i kullanıyoruz.

### Adım 25: Mağazayı aç (Open the Shop)

Pipeline'ı beklemeden hazır imajı elle deploy et. Manifest'teki imaj yer
tutucudur, gerçek imajı `set image` verir, o satırı atlama.

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
kubectl apply -n prod -f $REPO/k8s/juice-shop/prod/deployment.yaml
kubectl apply -n prod -f $REPO/k8s/juice-shop/prod/service.yaml
kubectl -n prod set image deployment/juice-shop juice-shop=rbozburun/juice-shop:3
kubectl -n prod rollout status deployment/juice-shop
```

Tarayıcıda `http://<node-ip>:30001` adresini aç.

### Adım 26: Mağazayı bağla (Connect the Shop)

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
kubectl apply -f $REPO/monitoring/juice-shop-servicemonitor.yaml
```

Bir dakika sonra Grafana Explore'da, veri kaynağı Prometheus iken `1` görmelisin:

```promql
up{job="juice-shop", namespace="prod"}
```

### Adım 27: Müşteriler geliyor (Customers Arrive)

```bash
REPO=https://raw.githubusercontent.com/rbozburun/devsecops-udemy/main
curl -fsSLO $REPO/monitoring/traffic.sh
bash traffic.sh $(hostname -I | awk '{print $1}')
```

Müşteriler rastgele anlarda girer, arama yapar, 1-3 ürüne bakar, bir kısmı satın
alır. 1 dakika, mağazada 1 saattir; bir gün 24 dakika sürer. Script her satırda
gerçek saati ve mağaza saatini yazar. Sayılar simülasyondur.

### Adım 28: En yoğun saati bul (Find the Busiest Hour)

Son mağaza saatindeki istek sayısı. Zirve 20:00, ikinci tepe 12:00:

```promql
# Type: Range
sum(increase(http_requests_count{job="juice-shop", namespace="prod"}[1m]))
```

Gerçek bir mağazada `1m` yerine `1h` yazıp son 7 güne bakarsın.

### Adım 29: Ne zaman satın alıyorlar? (When Do They Buy?)

Öğlen kalabalık, ama satış akşam. İlk siparişe kadar sonuç boş gelir:

```promql
# Type: Range
juiceshop_orders_placed_total{namespace="prod"}
- juiceshop_orders_placed_total{namespace="prod"} offset 1m
```

### Adım 30: Mağaza zirveyi kaldırıyor mu? (Can the Shop Carry the Peak?)

İşlemci kullanımı (sınır 0.5 çekirdek):

```promql
# Type: Range
sum(rate(container_cpu_usage_seconds_total{namespace="prod", container="juice-shop"}[2m]))
```

Sunucu hataları, `0` olmalı:

```promql
# Type: Range
sum(increase(http_requests_count{namespace="prod", status_code="5XX"}[1m])) or vector(0)
```

---

## Temizlik

```bash
kubectl -n monitoring delete servicemonitor juice-shop
kubectl -n prod delete deployment,service juice-shop
helm uninstall alloy loki monitoring -n monitoring
helm uninstall falco -n falco
kubectl delete ns monitoring falco
kubectl -n stage delete deployment,service clean-demo-app
```
