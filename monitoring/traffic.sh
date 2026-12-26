#!/usr/bin/env bash
# Simulate one day of customers in the shop, at a small scale. One minute stands
# for one hour, so the day takes 24 minutes. Customers arrive at random moments,
# search, look at a few products, and some of them buy.
#
# Usage:  ./traffic.sh <k3s-node-ip> [nodeport]     (default port: 30001, prod)
set -euo pipefail
export LC_ALL=C

BASE="http://${1:?usage: traffic.sh <k3s-node-ip> [nodeport]}:${2:-30001}"
HOUR_SECONDS="${HOUR_SECONDS:-60}"

#       00 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23
VISITS=( 6  4  3  2  2  3  6 10 14 18 22 28 40 34 22 20 22 26 30 38 46 42 24 12)
ORDERS=( 0  0  0  0  0  0  0  1  1  1  1  1  2  1  1  1  1  2  3  5  8  7  3  1)
SEARCHES=(apple orange lemon banana melon juice)

get() { curl -s -m 10 -o /dev/null "$BASE$1" || true; }
post() { curl -sf -m 10 -H 'Content-Type: application/json' "${@:3}" -d "$2" "${BASE}$1"; }

# Home page, one search, then one to three products.
customer() {
  get "/"
  sleep $((RANDOM % 2))
  get "/rest/products/search?q=${SEARCHES[RANDOM % ${#SEARCHES[@]}]}"
  for ((p = RANDOM % 3; p >= 0; p--)); do
    sleep $((RANDOM % 3))
    id=$((RANDOM % 10 + 1))
    get "/api/Products/$id"
    get "/rest/products/$id/reviews"
  done
}

order() {
  post /api/BasketItems/ "{\"ProductId\":$1,\"BasketId\":\"$BID\",\"quantity\":1}" -H "Authorization: Bearer $TOKEN" >/dev/null &&
    post "/rest/basket/$BID/checkout" '{}' -H "Authorization: Bearer $TOKEN" >/dev/null ||
    echo "  order failed, is product $1 out of stock?"
}

# Pauses between customers: random moments, spread over the hour.
pauses() {
  awk -v n="$1" -v len="$HOUR_SECONDS" -v seed="$RANDOM" 'BEGIN {
    srand(seed)
    for (v = 0; v < n; v++) { t = (v + rand()) * len * 0.9 / n; printf "%.2f\n", t - p; p = t }
  }'
}

# One registered customer places all the orders.
EMAIL="demo-$(date +%s)@example.com"; PASS="Demo-$RANDOM-$RANDOM"
post /api/Users/ "{\"email\":\"$EMAIL\",\"password\":\"$PASS\",\"passwordRepeat\":\"$PASS\"}" >/dev/null
LOGIN=$(post /rest/user/login "{\"email\":\"$EMAIL\",\"password\":\"$PASS\"}")
TOKEN=$(sed -E 's/.*"token":"([^"]+)".*/\1/' <<<"$LOGIN")
BID=$(sed -E 's/.*"bid":([0-9]+).*/\1/' <<<"$LOGIN")

start=$SECONDS
for h in "${!VISITS[@]}"; do
  visits=${VISITS[h]}; orders=${ORDERS[h]}
  printf '%s  shop hour %02d:00  customers=%s orders=%s\n' "$(date +%T)" "$h" "$visits" "$orders"
  v=0
  for pause in $(pauses "$visits"); do
    sleep "$pause"
    customer &
    # Spread this hour's orders evenly over its customers.
    if (((v + 1) * orders / visits > v * orders / visits)); then order $((v % 5 + 1)); fi
    v=$((v + 1))
  done
  while ((SECONDS - start < (h + 1) * HOUR_SECONDS)); do sleep 0.2; done
done
wait
echo "The day is over."
