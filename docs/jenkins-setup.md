# Jenkins Setup Checklist

Manual, one-time configuration required in Jenkins before `Jenkinsfile.juice-shop`
and `Jenkinsfile.clean-demo-app` can run. Pipeline code cannot set these —
they live in the Jenkins UI.

## 1. Credentials (Manage Jenkins -> Credentials)

| ID                | Kind                  | Used for                                   |
|-------------------|-----------------------|---------------------------------------------|
| `kubeconfig`      | Secret file            | `/etc/rancher/k3s/k3s.yaml` from the k3s node, with `server:` changed to `https://<k3s-node-private-ip>:6443` |
| `dockerhub-creds` | Username with password | Docker Hub login (username + access token) used by the `Push Image` stage |

## 2. SonarQube Server (System Settings -> SonarQube servers)

- Name: `SonarServer` (must match `withSonarQubeEnv('SonarServer')` in both Jenkinsfiles)
- Server URL: `http://localhost:9000` (SonarQube runs on the Jenkins Master per your setup)
- Server authentication token: generate in SonarQube under *My Account -> Security*

## 3. SonarQube Scanner Tool (Manage Jenkins -> Tools)

- Name: `sonar-scanner` (must match `tool 'sonar-scanner'` in both Jenkinsfiles)
- Install automatically, or point at an existing install

## 4. SonarQube Webhook (SonarQube UI -> Administration -> Configuration -> Webhooks)

- URL: `http://<jenkins-master-address>:8080/sonarqube-webhook/`
- Required for the `waitForQualityGate` step to receive the pass/fail result.
  Without this, the SAST stage will time out after 5 minutes instead of
  failing/passing immediately.

## 5. SonarQube Quality Gate (SonarQube UI -> Quality Gates)

This is what makes the SAST stage the *only* stage that breaks the build.
Create (or edit) a gate with a condition that trips on real findings, e.g.:

- Condition: **Security Rating** is worse than **A**, on **Overall Code**

Create these Sonar projects with these exact keys (each Jenkinsfile hardcodes
`SONAR_PROJECT_KEY` to match):

- `juice-shop`
- `clean-demo-app`
- `clean-demo-app-vulnerable` (Falco demo, report only)

Assign the gate to `juice-shop` and `clean-demo-app` so it applies consistently.
The vulnerable job does not wait for the gate, so its result never stops the build.

## 6. OWASP Dependency-Check Tool (Manage Jenkins -> Tools)

- Requires the [OWASP Dependency-Check Jenkins plugin](https://plugins.jenkins.io/dependency-check-jenkins-plugin/)
- Name: `Dependency_Check` (must match `odcInstallation: 'Dependency_Check'`)

## 7. Jenkinsfile environment placeholders

Before running, fill in `K3S_NODE_IP` (private IP of the k3s node) in
**both** `Jenkinsfile.juice-shop` and `Jenkinsfile.clean-demo-app`.
Everything else (`APP_GIT_URL`, `APP_BRANCH`, `DOCKERHUB_REPO`) is already
hardcoded per file, since each file is dedicated to one app.

If your Docker Hub repo is **private**, k3s also needs pull credentials:

```bash
kubectl -n stage create secret docker-registry regcred \
  --docker-username=<user> --docker-password=<token> --docker-email=<email>
kubectl -n prod create secret docker-registry regcred \
  --docker-username=<user> --docker-password=<token> --docker-email=<email>
```

Then add to all four `k8s/stage/deployment.yaml` and `k8s/prod/deployment.yaml`
files — two live in the `juice-shop` fork, two in `clean-demo-app`:

```yaml
spec:
  template:
    spec:
      imagePullSecrets:
        - name: regcred
```

## 8. Three Jenkins jobs, three Jenkinsfiles, two app repos

Each app owns its own GitHub repo, including its own `k8s/stage/` and
`k8s/prod/` manifests — nothing deploy-related lives in this
(`devsecops-udemy`) repo anymore. This repo only keeps reference copies
under `k8s/juice-shop/` and `k8s/clean-demo-app/` for teaching purposes;
the pipelines never read those.

| Jenkins job name  | File                        | App repo                                   | Branch   | Expected result |
|--------------------|------------------------------|-----------------------------------------------|----------|------------------|
| `clean-demo-app`   | `Jenkinsfile.clean-demo-app` | `https://github.com/rbozburun/clean-demo-app`  | `main`   | Quality Gate passes, full run to prod |
| `juice-shop`       | `Jenkinsfile.juice-shop`     | `https://github.com/rbozburun/juice-shop`      | `master` | Quality Gate fails at SAST, pipeline stops |
| `clean-demo-app-vulnerable` | `Jenkinsfile.clean-demo-app-vulnerable` | `https://github.com/rbozburun/clean-demo-app` | `vulnerable` | SAST only reports, deploys to stage only (Falco demo) |

`juice-shop` points at **our fork**, not upstream `juice-shop/juice-shop` —
upstream doesn't have (and shouldn't need) our `k8s/` manifests, and this is
also where the deliberate SAST-breaking finding will live.

They point at two different apps on purpose: Juice Shop has far too many
real findings to isolate "just the one SAST issue" cleanly, so the no-break
demo uses a tiny purpose-built static app instead. Its `main` branch has no
findings — nothing to fix, nothing to toggle. Its `vulnerable` branch is only
for the Falco demo and has its own job.

One name per app everywhere: GitHub repo, Docker Hub repo, Jenkins job name,
SonarQube project key are all identical (`juice-shop` / `clean-demo-app`). The
exception is the vulnerable build: its job and Sonar project are named
`clean-demo-app-vulnerable`, and its images are tagged `vulnerable-<build number>`.

Each job is set up as a "Pipeline" job with its **matching Jenkinsfile
pasted directly into the job config** ("Pipeline script", not "Pipeline
script from SCM"). Since each app repo now carries its own `k8s/`, the
`Checkout` stage only needs to clone the app itself, into `./src` — no
extra checkout step for this repo.

### Both apps live side by side

Each app gets its own Deployment/Service name (`juice-shop` or
`clean-demo-app`) and its own NodePort in both namespaces, so running one
job never overwrites the other's deployment:

| App              | stage NodePort | prod NodePort |
|-------------------|-----------------|-----------------|
| `juice-shop`       | `30000`           | `30001`           |
| `clean-demo-app`   | `30002`           | `30003`           |

These are fixed in each app repo's `k8s/stage/service.yaml` and
`k8s/prod/service.yaml`. `clean-demo-app-vulnerable` deploys to the same
`clean-demo-app` Deployment in `stage` and replaces the clean build; run the
`clean-demo-app` job to put it back. The `DAST` stage reads the actual NodePort back
from the cluster after deploy (doesn't hardcode it), so it always targets
the right one.

## 9. Security Groups

- k3s node: allow inbound `6443` (kubeconfig access from Jenkins slave) and
  `30000-30003` (NodePort access for DAST and browser access from Jenkins slave/your machine)
- Jenkins master: allow inbound `8080` from the SonarQube host (same host here, so N/A) and from the k3s node if you use the SonarQube webhook from elsewhere
