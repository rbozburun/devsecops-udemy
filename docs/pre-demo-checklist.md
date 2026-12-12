# Pre-Demo Checklist

Run through this before presenting, in order. Each step has a verification
you can run from the Jenkins slave (`TR-Slave1`) unless noted otherwise.

## Infra

- [ ] Jenkins Master reachable, agent `TR-Slave1` shows **Online**
- [ ] k3s node reachable: `kubectl get nodes` (via `KUBECONFIG`) -> `Ready`
- [ ] Namespaces exist: `kubectl get ns` -> `stage`, `prod` present
- [ ] Security groups: `6443` and `30000-30003` open from Jenkins slave to k3s node

## Tools on Jenkins Slave

```bash
docker run --rm tenable/terrascan version
docker run --rm trufflesecurity/trufflehog --version
docker run --rm aquasec/trivy --version
docker run --rm zaproxy/zap-stable zap.sh -version
kubectl version --client
docker info   # confirms docker daemon + socket access for Trivy local-image scan
```

## SonarQube

- [ ] SonarQube UI reachable on the Jenkins Master: `http://<master>:9000`
- [ ] Webhook configured and pointing at Jenkins (`/sonarqube-webhook/`)
- [ ] Projects `juice-shop` and `clean-demo-app` exist, Quality Gate with a
      real-finding condition (e.g. Security Rating < A) assigned to both
- [ ] Jenkins `SonarServer` system config + `sonar-scanner` tool both present

## Docker Hub

- [ ] `dockerhub-creds` credential in Jenkins is valid: `docker login` test
- [ ] `rbozburun/juice-shop` and `rbozburun/clean-demo-app` repos exist on Docker Hub, both **public**

## App Repos

- [ ] `https://github.com/rbozburun/clean-demo-app` has `k8s/stage/` and `k8s/prod/`
- [ ] `https://github.com/rbozburun/juice-shop` (our fork) has `k8s/stage/` and `k8s/prod/`

## Jenkins Jobs

- [ ] `K3S_NODE_IP` filled in at the top of both `Jenkinsfile.juice-shop` and `Jenkinsfile.clean-demo-app`
- [ ] `clean-demo-app` job exists, "Pipeline script" = contents of `Jenkinsfile.clean-demo-app`
- [ ] `juice-shop` job exists, "Pipeline script" = contents of `Jenkinsfile.juice-shop`
- [ ] `kubeconfig` credential present and valid (test with `kubectl get ns` against KUBECONFIG, or run a build)

## Dry Run (do this at least once before the live demo)

- [ ] Run `clean-demo-app` end to end -> confirm it reaches `Approval` and `Deploy Prod` succeeds
- [ ] Run `juice-shop` -> confirm it stops at the SAST Quality Gate, pipeline marked **failed**, no deploy happened
- [ ] Open `http://<k3s-node-ip>:30002` (clean-demo-app stage) and `http://<k3s-node-ip>:30003` (clean-demo-app prod) to confirm it's live
- [ ] If you later get `juice-shop` past its gate too: `http://<k3s-node-ip>:30000` (stage) / `:30001` (prod)
- [ ] Both apps' pods coexist in `stage` (and `prod`): `kubectl -n stage get deploy,svc` shows both `juice-shop` and `clean-demo-app` without either overwriting the other
- [ ] Check the `Container Scanning Report`, `DAST Report` and Dependency-Check report all render in Jenkins (not just archived files)
