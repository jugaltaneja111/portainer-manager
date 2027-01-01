#!/bin/sh
# Seeds the disposable ptr-test Portainer (see docker-compose.yml). Idempotent:
# every step tolerates "already exists". Never point this at production.
set -eu
apk add --no-cache -q curl jq docker-cli >/dev/null

P="${PORTAINER:-http://portainer:9000}"
USER=admin
PASS=testpass12345

echo "waiting for $P"
i=0
until curl -fs "$P/api/system/status" >/dev/null; do
  i=$((i + 1)); [ "$i" -gt 60 ] && { echo "portainer not up"; exit 1; }
  sleep 1
done

# First-run admin. 409 once it exists.
curl -s -o /dev/null -w 'admin init: %{http_code}\n' -X POST "$P/api/users/admin/init" \
  -H 'Content-Type: application/json' -d "{\"Username\":\"$USER\",\"Password\":\"$PASS\"}"

JWT=$(curl -fs -X POST "$P/api/auth" -H 'Content-Type: application/json' \
  -d "{\"Username\":\"$USER\",\"Password\":\"$PASS\"}" | jq -r .jwt)
[ -n "$JWT" ] && [ "$JWT" != null ] || { echo "login failed"; exit 1; }
AUTH="Authorization: Bearer $JWT"

# Environment: the dind sidecar over plain TCP.
ENV_ID=$(curl -fs "$P/api/endpoints" -H "$AUTH" | jq -r '.[] | select(.Name=="dind") | .Id' | head -n1)
if [ -z "$ENV_ID" ]; then
  ENV_ID=$(curl -fs -X POST "$P/api/endpoints" -H "$AUTH" \
    -F Name=dind -F EndpointCreationType=1 -F URL=tcp://dind:2375 | jq -r .Id)
fi
[ -n "$ENV_ID" ] && [ "$ENV_ID" != null ] || { echo "environment create failed"; exit 1; }
echo "environment dind: $ENV_ID"

# The same engine over its socket, the way a Portainer usually reaches its own
# host. Only there does Portainer wait for long image pulls.
if ! curl -fs "$P/api/endpoints" -H "$AUTH" | jq -e '.[] | select(.Name=="dind-socket")' >/dev/null; then
  curl -fs -o /dev/null -w 'environment dind-socket: %{http_code}\n' -X POST "$P/api/endpoints" -H "$AUTH" \
    -F Name=dind-socket -F EndpointCreationType=1
fi

# Sample resources, created directly on dind.
docker network create sample-net >/dev/null 2>&1 || true
docker volume create sample-data >/dev/null 2>&1 || true
docker pull -q nginx:alpine >/dev/null
docker pull -q alpine:3.20 >/dev/null
docker run -d --name web --network sample-net -p 8080:80 -v sample-data:/usr/share/nginx/html \
  --restart unless-stopped nginx:alpine >/dev/null 2>&1 || true
docker run -d --name ticker alpine:3.20 sh -c 'i=0; while true; do i=$((i+1)); echo "tick $i"; echo "err $i" >&2; sleep 2; done' \
  >/dev/null 2>&1 || true
docker run -d --name tty-shell -t alpine:3.20 sh >/dev/null 2>&1 || true
docker create --name stopped alpine:3.20 true >/dev/null 2>&1 || true

# A Portainer-managed compose stack.
if ! curl -fs "$P/api/stacks" -H "$AUTH" | jq -e '.[] | select(.Name=="demo")' >/dev/null; then
  COMPOSE='services:
  app:
    image: nginx:alpine
    environment:
      - GREETING=${GREETING}
  cache:
    image: redis:7-alpine
'
  jq -n --arg c "$COMPOSE" '{name:"demo", stackFileContent:$c, env:[{name:"GREETING",value:"hello"}]}' |
    curl -s -o /dev/null -w 'stack demo: %{http_code}\n' -X POST \
      "$P/api/stacks/create/standalone/string?endpointId=$ENV_ID" -H "$AUTH" \
      -H 'Content-Type: application/json' --data-binary @-
fi
echo "seed done"
