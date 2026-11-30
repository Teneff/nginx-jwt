#!/bin/sh
# Starts the image and checks startup, template rendering and JWT authorization.
#
# Usage: test/smoke.sh <image>
# Requires: docker, curl, openssl

set -eu

image=${1:?usage: $0 <image>}
name="nginx-jwt-smoke-$$"
workdir=$(mktemp -d)

cleanup() {
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "--- container logs" >&2
        docker logs "$name" >&2 || true
    fi
    docker rm -f "$name" >/dev/null 2>&1 || true
    rm -rf "$workdir"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

fail() {
    echo "not ok - $*" >&2
    exit 1
}

pass() {
    echo "ok - $*"
}

base64url() {
    openssl base64 -A | tr '+/' '-_' | tr -d '='
}

# sign_jwt <secret> <expiry as unix time>
sign_jwt() {
    header=$(printf '{"alg":"HS256","typ":"JWT","kid":"smoke"}' | base64url)
    payload=$(printf '{"sub":"smoke","exp":%s}' "$2" | base64url)
    signature=$(printf '%s.%s' "$header" "$payload" |
        openssl dgst -sha256 -hmac "$1" -binary | base64url)
    printf '%s.%s.%s' "$header" "$payload" "$signature"
}

# expect <description> <status> <curl arguments>...
expect() {
    description=$1
    want=$2
    shift 2
    got=$(curl -sS --max-time 10 -o "$workdir/body" -w '%{http_code}' "$@") ||
        fail "$description: request failed"
    [ "$got" = "$want" ] || fail "$description: expected HTTP $want, got $got"
    pass "$description"
}

# Port 8081 plays the part of both the identity provider and the backend.
mkdir "$workdir/templates"
cat >"$workdir/templates/smoke.conf.template" <<'EOF'
proxy_cache_path /var/cache/nginx levels=1 keys_zone=jwks:1m;

server {
    listen ${SMOKE_PORT};

    location / {
        return 200 "open";
    }

    location /protected {
        auth_jwt             "smoke";
        auth_jwt_key_request /jwks_uri;
        proxy_pass           http://127.0.0.1:8081/backend;
    }

    location = /jwks_uri {
        internal;
        proxy_cache       jwks;
        proxy_cache_valid 200 1m;
        proxy_pass        http://127.0.0.1:8081/jwks;
    }
}

server {
    listen 127.0.0.1:8081;

    location = /jwks {
        default_type application/json;
        return 200 '{"keys":[{"kty":"oct","kid":"smoke","alg":"HS256","k":"${SMOKE_KEY}"}]}';
    }

    location = /backend {
        return 200 "protected";
    }
}
EOF
# The container user differs from the host user, so it needs read access.
chmod 755 "$workdir/templates"
chmod 644 "$workdir/templates/smoke.conf.template"

secret="smoke-test-secret-not-used-anywhere-else"
now=$(date +%s)

docker run -d --name "$name" \
    -e SMOKE_PORT=9090 \
    -e SMOKE_KEY="$(printf '%s' "$secret" | base64url)" \
    -v "$workdir/templates:/etc/nginx/templates:ro" \
    -p 127.0.0.1::8080 \
    -p 127.0.0.1::9090 \
    "$image" >/dev/null

default_address=$(docker port "$name" 8080/tcp) || fail "container exited during startup"
address=$(docker port "$name" 9090/tcp) || fail "container exited during startup"
url="http://$address"

attempts=0
until curl -s --max-time 2 -o /dev/null "$url/"; do
    [ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ] ||
        fail "container exited during startup"
    attempts=$((attempts + 1))
    [ "$attempts" -lt 30 ] || fail "nginx did not answer in time"
    sleep 1
done
pass "container starts"

[ "$(docker exec "$name" id -u)" != 0 ] || fail "container runs as root"
pass "container runs as a non-root user"

expect "default site answers on port 8080" 404 "http://$default_address/"

expect "template is rendered and served" 200 "$url/"
grep -qx "open" "$workdir/body" || fail "unexpected body from the open location"

expect "request without a token is rejected" 401 "$url/protected"

expect "token with a wrong signature is rejected" 401 \
    -H "Authorization: Bearer $(sign_jwt "wrong-$secret" $((now + 600)))" "$url/protected"

expect "expired token is rejected" 401 \
    -H "Authorization: Bearer $(sign_jwt "$secret" $((now - 600)))" "$url/protected"

expect "valid token is accepted" 200 \
    -H "Authorization: Bearer $(sign_jwt "$secret" $((now + 600)))" "$url/protected"
grep -qx "protected" "$workdir/body" || fail "unexpected body from the protected location"

docker exec "$name" sh -c 'find /var/cache/nginx -type f | grep -q .' ||
    fail "JWKS response was not written to the cache"
pass "cache directory is writable"

if docker logs "$name" 2>&1 | grep -E '\[(emerg|alert|crit)\]|Permission denied|ERROR:'; then
    fail "errors found in the container logs"
fi
pass "no errors in the container logs"
