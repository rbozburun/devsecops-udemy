#!/usr/bin/env bash
# Simulate one day of customers in Juice Shop. One minute stands for one hour,
# so the whole day takes 24 minutes. The numbers are made up for the course.
#
# Usage:  ./traffic.sh <k3s-node-ip> [nodeport]     (default port: 30001, prod)
set -euo pipefail

BASE="http://${1:?usage: traffic.sh <k3s-node-ip> [nodeport]}:${2:-30001}"
HOUR_SECONDS="${HOUR_SECONDS:-60}"

#       00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23
VISITS=( 6  4  3  2  2  3  6 10 14 18 22 28 40 34 22 20 22 26 30 38 46 42 24 12)
ORDERS=( 0  0  0  0  0  0  0  1  1  1  1  1  2  1  1  1  1  2  3  5  8  7  3  1)

post() { curl -sf -m 10 -H 'Content-Type: application/json' "${@:3}" -d "$2" "${BASE}$1"; }

visit() {
  curl -s -m 10 -o /dev/null "$BASE/" -o /dev/null "$BASE/rest/products/search?q=" \
    -o /dev/null "$BASE/api/Products/1" || true
}

order() {
  post /api/BasketItems/ "{\"ProductId\":$1,\"BasketId\":\"$BID\",\"quantity\":1}" -H "Authorization: Bearer $TOKEN" >/dev/null &&
    post "/rest/basket/$BID/checkout" '{}' -H "Authorization: Bearer $TOKEN" >/dev/null ||
    echo "  order failed, is product $1 out of stock?"
}

# One demo customer places all the orders.
EMAIL="demo-$(date +%s)@example.com"; PASS="Demo-$RANDOM-$RANDOM"
post /api/Users/ "{\"email\":\"$EMAIL\",\"password\":\"$PASS\",\"passwordRepeat\":\"$PASS\"}" >/dev/null
LOGIN=$(post /rest/user/login "{\"email\":\"$EMAIL\",\"password\":\"$PASS\"}")
TOKEN=$(sed -E 's/.*"token":"([^"]+)".*/\1/' <<<"$LOGIN")
BID=$(sed -E 's/.*"bid":([0-9]+).*/\1/' <<<"$LOGIN")

for h in "${!VISITS[@]}"; do
  printf '%s  shop hour %02d:00  visits=%s orders=%s\n' "$(date +%T)" "$h" "${VISITS[h]}" "${ORDERS[h]}"
  end=$((SECONDS + HOUR_SECONDS))
  for ((o = 0; o < ORDERS[h]; o++)); do order $((o % 5 + 1)); done
  gap=$(awk "BEGIN{print $HOUR_SECONDS * 0.8 / ${VISITS[h]}}")
  for ((v = 0; v < VISITS[h]; v++)); do visit & sleep "$gap"; done
  wait
  while ((SECONDS < end)); do sleep 0.2; done
done
echo "The day is over."
