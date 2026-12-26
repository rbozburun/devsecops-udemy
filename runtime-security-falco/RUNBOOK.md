# Runtime Security with Falco — hands-on runbook

The exact, ordered steps for the Falco demo. This is both the script I follow
when running it over SSH and the source for the new hands-on slides. Everything
here has been designed around how the apps actually behave (the command
injection and the alerts were verified locally on a Linux container).

## The story the demo tells

1. Shift-left scans (Terrascan, TruffleHog, Dependency-Check, SonarQube, Trivy,
   ZAP) check what we **ship**. None of them sees what a container **does** once
   it is running.
2. We deploy an app with a command injection. An attacker reaches it with a
   single `curl` and runs commands inside the container.
3. Falco catches it — some of it out of the box, the rest with one custom rule.
4. The custom rule is too broad and fires on normal traffic too. We tune it.
   That tuning loop is the real day-2 job, and it mirrors how we triage SAST and
   DAST findings in the pipeline.

## Topology (as the course builds it)

```
your laptop ──SSH──> Jenkins Slave (Ubuntu, docker + kubectl + kubeconfig)
                            │  kubectl -> 6443
                            ▼
                     k3s node (Ubuntu 24.04)
                     ├─ ns stage : clean-demo-app (vulnerable)  NodePort 30002
                     ├─ ns prod  : ...
                     └─ ns falco : falco + falcosidekick (DaemonSet)
```

I work from the slave. The slave already has the kubeconfig pointing at the k3s
node, so every `kubectl` below runs on the slave and acts on the k3s cluster.

---

## Step 0 — Pre-flight on the k3s node (driver readiness)

SSH to the k3s node (or run via the slave) and confirm the eBPF driver will work
without compiling anything:

```bash
uname -r                     # expect 6.x on Ubuntu 24.04 (>= 5.8 is enough)
ls /sys/kernel/btf/vmlinux   # must exist -> modern_ebpf is good to go
```

📸 **Screenshot:** kernel version + BTF file present.

## Step 1 — Install Falco (Helm)

Helm runs wherever your kubeconfig is (the slave is fine):

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update
helm install falco falcosecurity/falco \
  --namespace falco --create-namespace \
  -f falco-values.yaml
```

`falco-values.yaml` (in this folder) sets the three things that matter on k3s:
`driver.kind=modern_ebpf`, the **k3s containerd socket**
(`/run/k3s/containerd/containerd.sock` — the #1 k3s gotcha), and our custom rule.

Confirm it is running and the driver loaded:

```bash
kubectl -n falco get pods
kubectl -n falco logs -l app.kubernetes.io/name=falco | grep -i "driver\|falco initialized\|rules"
```

📸 **Screenshot:** Falco pod `Running`, log line showing the modern_ebpf probe
and "rules loaded".

## Step 2 — Deploy the vulnerable app

Run the `clean-demo-app-vulnerable` Jenkins job (`Jenkinsfile.clean-demo-app-vulnerable`,
setup in `docs/jenkins-setup.md`). It checks out the `vulnerable` branch, runs SAST in
report-only mode, builds and pushes the image, and deploys it to `stage`.

Then check the result:

```bash
kubectl -n stage rollout status deployment/clean-demo-app
kubectl -n stage get svc clean-demo-app    # note the NodePort (30002)
```

It replaces the clean build in `stage`. Do not run the `clean-demo-app` job during the
demo: it would put the clean image back.

Without Jenkins, `deploy-vulnerable.sh` does the same build and deploy by hand (no SAST).

📸 **Screenshot:** deployment rolled out, service on NodePort 30002.

## Step 3 — Watch Falco

Leave this running in its own terminal/pane for the rest of the demo:

```bash
kubectl -n falco logs -l app.kubernetes.io/name=falco -f
```

## Step 4 — Attack with curl

From the slave (or your laptop if the SG allows the NodePort). `attack.sh`
walks these one at a time:

```bash
NODE=<k3s-node-ip>
curl "http://$NODE:30002/api/ping?host=8.8.8.8"          # benign
curl "http://$NODE:30002/api/ping?host=8.8.8.8;id"       # injection -> runs id
curl "http://$NODE:30002/api/ping?host=;cat%20/etc/shadow"
curl "http://$NODE:30002/api/ping?host=;sh%20-c%20id"
```

Expected alerts:

| curl | Rule that fires | Source |
|---|---|---|
| `;cat /etc/shadow` | **Read sensitive file untrusted** | Falco default |
| `;id` / `;sh -c id` | **Shell spawned by web app** | our custom rule |
| benign `host=8.8.8.8` | **Shell spawned by web app** (false positive!) | our custom rule |

The benign request fires the custom rule because the app itself runs `ping` via
a shell. That is deliberate — it sets up Step 6.

📸 **Screenshot:** the Falco log with a `Read sensitive file untrusted` alert
and a `Shell spawned by web app` alert, pod/namespace/image fields populated.

## Step 5 — Read an alert, field by field

Pick one alert line and map it to the rule (ties back to the "Falco Rule
Anatomy", "Conditions & Fields" slides). Point out `k8s.ns.name=stage`,
`k8s.pod.name=...`, `proc.cmdline`, `container.image.repository`.

## Step 6 — Tune the false positive

The benign ping fires our rule. The fix is NOT to delete the rule — it is to
add a narrow exception for the one legitimate case. In `custom-rules.yaml`,
extend the rule so a shell that only runs `ping` is allowed, and re-apply:

```bash
helm upgrade falco falcosecurity/falco -n falco -f falco-values.yaml
```

Then re-run Step 4: the benign ping is now quiet, the injection still alerts.
This is the same triage we do for SAST/DAST findings — keep the signal, drop
the noise.

📸 **Screenshot:** benign request → no alert; injection → alert still fires.

## Step 7 — Route the alert somewhere (Falcosidekick)

`falco-values.yaml` enables Falcosidekick + its web UI. Show the UI feed, and
(optionally) a Slack webhook so an alert lands in a channel in real time. This
is the bridge to the Monitoring/Grafana section.

📸 **Screenshot:** Falcosidekick web UI showing the alerts; (optional) Slack message.

## Files for the follow-up sections

The slides after this demo download these files. The install command is at the
top of each one.

| File | Used for |
|---|---|
| `runtime-security-falco/talon-values.yaml` | Falco Talon: delete the attacked pod, `stage` only |
| `monitoring/loki-values.yaml` | Loki: single pod, logs are not persistent |
| `monitoring/config.alloy` | Grafana Alloy: collect logs from `stage`, `prod` and `falco` |

## Teardown

```bash
helm uninstall falco -n falco
kubectl delete ns falco
kubectl -n stage delete deployment,service clean-demo-app
```

---

## New slides to add (Falco section, after the current slide 153)

Existing 139–153 cover the theory well. These add the hands-on half:

| # | Slide | Built from |
|---|---|---|
| A | Falco Demo — the plan (topology diagram above) | this runbook |
| B | Install Falco on k3s (Helm + the containerd-socket gotcha) | Steps 0–1 |
| C | Deploy the vulnerable app (command injection recap) | Step 2 |
| D | Attack it with curl — defaults catch the /etc/shadow read | Steps 3–4 |
| E | Write a Custom Rule — catch the injected shell | Steps 4–5 + custom-rules.yaml |
| F | Tune the false positive (benign ping) | Step 6 |
| G | Route alerts with Falcosidekick | Step 7 |
| H | Detection ≠ Prevention / wrap-up | — |

Slide E closes the loop the current deck already opens: slide 150's note points
to a "Write a Custom Rule" slide that doesn't exist yet, and slide 151's title
is "Fields we used today" with no demo behind it. These slides are that demo.
