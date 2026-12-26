#!/usr/bin/env bash
# Deploy the VULNERABLE build of clean-demo-app to the stage namespace.
# Run this on the Jenkins slave (it has docker + kubectl + the kubeconfig that
# points at the k3s node). Fallback for when Jenkins is not available: the
# normal way is the clean-demo-app-vulnerable job
# (Jenkinsfile.clean-demo-app-vulnerable). This script skips the SAST stage.
set -euo pipefail

IMAGE="${IMAGE:-rbozburun/clean-demo-app:vulnerable}"
APP_BRANCH="${APP_BRANCH:-vulnerable}"
APP_GIT_URL="${APP_GIT_URL:-https://github.com/rbozburun/clean-demo-app}"
NS="${NS:-stage}"

echo "=== 1. Build the vulnerable image on the slave ==="
rm -rf /tmp/cda && git clone --branch "$APP_BRANCH" --depth 1 "$APP_GIT_URL" /tmp/cda
docker build -t "$IMAGE" /tmp/cda

echo "=== 2. Push it (so k3s can pull it) ==="
# Needs `docker login` once; the pipeline uses the dockerhub-creds credential.
docker push "$IMAGE"

echo "=== 3. Deploy to the $NS namespace ==="
kubectl -n "$NS" apply -f /tmp/cda/k8s/"$NS"/
kubectl -n "$NS" set image deployment/clean-demo-app clean-demo-app="$IMAGE"
kubectl -n "$NS" rollout status deployment/clean-demo-app

echo "=== 4. Where it is listening ==="
NODE_PORT=$(kubectl -n "$NS" get svc clean-demo-app -o jsonpath='{.spec.ports[0].nodePort}')
echo "clean-demo-app (vulnerable) is up in '$NS' on NodePort ${NODE_PORT}"
echo "Try:   curl \"http://<k3s-node-ip>:${NODE_PORT}/api/ping?host=8.8.8.8\""
