# Jenkins kurulumu

Pipeline'ları çalıştırmadan önce Jenkins ve SonarQube arayüzünde bir kez yapman
gereken ayarlar. Bunlar koddan yapılamaz.

Tabloda ve başlıklarda geçen adları **aynen** yaz, Jenkinsfile'lar bu adları arar.

## 1. Credentials (Manage Jenkins > Credentials)

| ID | Tür | Ne için? |
|---|---|---|
| `kubeconfig` | Secret file | K3s node'undaki `/etc/rancher/k3s/k3s.yaml` dosyası. İçindeki `server:` satırını `https://<k3s-node-private-ip>:6443` yap |
| `dockerhub-creds` | Username with password | `Push Image` adımının Docker Hub girişi. Şifre yerine access token kullan |

## 2. SonarQube sunucusu (Manage Jenkins > System > SonarQube servers)

- Ad: `Sonar Server` (boşluklu)
- Server URL: `http://localhost:9000` (SonarQube, Jenkins Master ile aynı makinedeyse)
- Authentication token: SonarQube'da **My Account > Security** altında oluştur

## 3. SonarQube Scanner (Manage Jenkins > Tools)

- Ad: `sonar-scanner`
- "Install automatically" seçilebilir

## 4. Quality Gate (SonarQube > Quality Gates)

Pipeline'ı durdurabilen tek tarama SAST'tır, kararı da bu Quality Gate verir.
Şu koşulla bir Quality Gate oluştur:

- **Overall Code** üzerinde **Security Rating**, **A**'dan kötüyse başarısız

Sonra SonarQube'da bu key'lerle üç proje oluştur:

| Proje key'i | Quality Gate |
|---|---|
| `juice-shop` | Yukarıdakini ata |
| `clean-demo-app` | Yukarıdakini ata |
| `clean-demo-app-vulnerable` | Gerekmez, bu job sonucu beklemez |

Webhook gerekmez. Tarayıcı, sonucu SonarQube'dan kendisi bekler
(`sonar.qualitygate.wait=true`, en fazla 5 dakika).

## 5. OWASP Dependency-Check (Manage Jenkins > Tools)

- Önce [OWASP Dependency-Check eklentisini](https://plugins.jenkins.io/dependency-check-jenkins-plugin/) kur
- Ad: `Dependency_Check`

## 6. Jenkinsfile'larda değiştirmen gerekenler

| Değişken | Hangi dosyada? | Ne yazacaksın? |
|---|---|---|
| `DOCKERHUB_REPO` | Üçünde de | **Kendi** Docker Hub repo'n, örneğin `<kullanici-adin>/juice-shop`. Değiştirmezsen `Push Image` adımı hata verir |
| `K3S_NODE_IP` | `Jenkinsfile.juice-shop`, `Jenkinsfile.clean-demo-app` | Kendi K3s node'unun private IP adresi |

`APP_GIT_URL` aynı kalabilir, uygulama repoları herkese açıktır.

Docker Hub repo'n **private** ise K3s'in imajı çekebilmesi için şunu da yap:

```bash
kubectl -n stage create secret docker-registry regcred \
  --docker-username=<user> --docker-password=<token> --docker-email=<email>
kubectl -n prod create secret docker-registry regcred \
  --docker-username=<user> --docker-password=<token> --docker-email=<email>
```

Ardından uygulama repolarındaki `k8s/stage/deployment.yaml` ve
`k8s/prod/deployment.yaml` dosyalarına ekle. Bunun için uygulama reposunu
fork'laman ve `APP_GIT_URL`'e kendi fork'unu yazman gerekir:

```yaml
spec:
  template:
    spec:
      imagePullSecrets:
        - name: regcred
```

## 7. Üç Jenkins job'ı

Her job'ı "Pipeline" türünde oluştur. **Pipeline script** alanına ilgili
Jenkinsfile'ın içeriğini yapıştır ("Pipeline script from SCM" değil).

| Job adı | Dosya | Uygulama reposu | Branch | Beklenen sonuç |
|---|---|---|---|---|
| `clean-demo-app` | `Jenkinsfile.clean-demo-app` | [clean-demo-app](https://github.com/rbozburun/clean-demo-app) | `main` | Quality Gate'ten geçer, `prod`'a kadar gider |
| `juice-shop` | `Jenkinsfile.juice-shop` | [juice-shop](https://github.com/rbozburun/juice-shop) | `master` | SAST adımında Quality Gate'e takılır, durur |
| `clean-demo-app-vulnerable` | `Jenkinsfile.clean-demo-app-vulnerable` | [clean-demo-app](https://github.com/rbozburun/clean-demo-app) | `vulnerable` | SAST yalnızca raporlar, `stage`'e deploy eder (Falco bölümü) |

Kubernetes manifest'leri uygulama repolarının kendi `k8s/` klasöründedir.
Bu repodaki `k8s/` klasörünü pipeline'lar okumaz.

### Portlar

| Uygulama | `stage` | `prod` |
|---|---|---|
| `juice-shop` | 30000 | 30001 |
| `clean-demo-app` | 30002 | 30003 |

İki uygulama birbirinin üzerine yazmaz. `clean-demo-app-vulnerable` ise
`stage`'deki `clean-demo-app`'in yerine geçer. Temiz sürümü geri getirmek için
`clean-demo-app` job'ını çalıştır.

## 8. Security group

| Makine | Port | Kime açık olmalı? |
|---|---|---|
| K3s node | 6443 | Jenkins agent |
| K3s node | 30000-30003 | Jenkins agent ve kendi IP adresin |

Zafiyetli uygulamalar çalıştığı için bu portları herkese açma.
