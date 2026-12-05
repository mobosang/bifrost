#!/usr/bin/env bash
set -Eeuo pipefail

image=${1:?image required}
expected_version=${2:?version required}
: "${SMOKE_VOLUME:?isolated test volume required}"
previous_image=jjjjmo/bifrost:2.7.0-zh@sha256:8fa8d40da7a5c7122d1aef0b976e4297699251e182b34e6b21fd6b90fbce1d7c
previous_version=v2.7.0-zh
setup_token=$(openssl rand -hex 32)
echo "::add-mask::$setup_token"
endpoint=http://127.0.0.1:18080
trap 'docker logs bifrost-zh-smoke >&2 || true' ERR

start_gateway() {
  docker run -d --name bifrost-zh-smoke \
    -p 127.0.0.1:18080:8080 \
    -v "$SMOKE_VOLUME:/app/data" \
    -e "BIFROST_SETUP_TOKEN=$setup_token" \
    "$1" > /dev/null
  curl --fail --silent --show-error --connect-timeout 2 --max-time 5 --retry 60 --retry-all-errors \
    --retry-delay 2 --retry-max-time 150 "$endpoint/health" > /dev/null
}

stop_gateway() {
  docker stop bifrost-zh-smoke > /dev/null
  docker rm bifrost-zh-smoke > /dev/null
}

verify_gateway() {
  local actual_version
  actual_version=$(curl --fail --silent --show-error \
    -H "X-Bifrost-Setup-Token: $setup_token" "$endpoint/api/version")
  if [[ "$actual_version" != "\"$1\"" ]]; then
    printf 'Expected version %s, got %s\n' "$1" "$actual_version" >&2
    return 1
  fi
  curl --fail --silent --show-error \
    -H "X-Bifrost-Setup-Token: $setup_token" "$endpoint/api/config?from_db=true" \
    | node -e 'let text=""; process.stdin.on("data",chunk=>text+=chunk); process.stdin.on("end",()=>{const config=JSON.parse(text); if(!config.is_db_connected || config.metadata?.upgrade_probe!=="preserved" || config.metadata?.onboarding_dismissed!==true) process.exit(1);});'
}

docker volume create "$SMOKE_VOLUME" > /dev/null
start_gateway "$previous_image"
curl --fail --silent --show-error \
  -H "X-Bifrost-Setup-Token: $setup_token" -H 'Content-Type: application/json' \
  -d '{"upgrade_probe":"preserved","onboarding_dismissed":true}' \
  "$endpoint/api/config/metadata" > /dev/null
stop_gateway

start_gateway "$image"
verify_gateway "$expected_version"
stop_gateway

# Exercise the older binary against the databases migrated by the new image.
start_gateway "$previous_image"
verify_gateway "$previous_version"
stop_gateway

start_gateway "$image"
verify_gateway "$expected_version"
html=$(curl --fail --silent --show-error "$endpoint/login")
grep -q '__bfBootText' <<< "$html"
printf 'Verified upgrade to %s and rollback to %s on the same volume\n' "$expected_version" "$previous_version"
