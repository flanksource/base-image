#!/usr/bin/env bash
set -euo pipefail

image=${1:?Usage: gavel-runner.sh IMAGE}
fixture_dir=$(realpath -- "$(dirname -- "$0")/gavel-runner")
sdk_version=$(sed -n 's/^ARG CLAUDE_AGENT_SDK_VERSION=//p' "$(dirname -- "$0")/../../Dockerfile.gavel-runner")
mkdir -p .tmp
scratch=$(mktemp -d "$PWD/.tmp/gavel-runner.XXXXXX")
volume=${scratch##*/}
runner=''

cleanup() {
  if [[ -n $runner ]]; then
    docker logs "$runner" >&2
    docker rm --force "$runner" >/dev/null
  fi
  docker volume rm "$volume" >/dev/null
  rm -rf -- "$scratch"
}

docker volume create "$volume" >/dev/null
trap cleanup EXIT
state_mount="type=volume,source=$volume,target=/home/gavel"

docker run --pull=never --rm --entrypoint sh "$image" -ec '
  test "$(id -u)" -ne 0
  test "$(pwd)" = /workspace
  test -w /workspace
  gavel version
  go version
  task --version
  dpkg-query --showformat "\${Version}\n" --show git | grep -q ppa
  jq -e ".privacy.usageStatisticsEnabled == false" /etc/gemini-cli/settings.json
  for tool in deps git node npm corepack pnpm yarn bun python3 uv uvx jq yq gh claude codex gemini tsx \
    betterleaks eslint golangci-lint jscpd markdownlint oxlint pyright react-doctor \
    ruff tsc tsrs uir vale
  do
    "$tool" --version
  done
'

# Without a network, as in a sandbox that denies npm: Captain needs the pinned SDK in place, in a
# directory it can write its bridge to.
docker run --pull=never --rm --network none --env "SDK_VERSION=${sdk_version:?}" \
  --workdir /home/gavel/.cache/captain/claude-agent --entrypoint sh "$image" -ec '
  test -O .
  test -w node_modules
  jq -e ".version == env.SDK_VERSION" node_modules/@anthropic-ai/claude-agent-sdk/package.json
  node --input-type=module --eval "await import(\"@anthropic-ai/claude-agent-sdk\")"
'

docker run --pull=never --rm --entrypoint cat "$image" /usr/local/bin/gavel > "$scratch/gavel"
chmod 0755 "$scratch/gavel"
ssh-keygen -q -t ed25519 -N '' -f "$scratch/client_key"
chmod 0644 "$scratch/client_key.pub"
host_key=$(docker run --pull=never --rm --mount "$state_mount" "$image" ssh host-key)

start_ssh() {
  runner=$(docker run --pull=never --detach --init --publish 127.0.0.1::2222 \
    --mount "$state_mount" \
    --mount "type=bind,source=$scratch/client_key.pub,target=/run/gavel/authorized_keys,readonly" \
    "$image")
  ssh_port=$(docker port "$runner" 2222/tcp)
  ssh_port=${ssh_port##*:}
  printf '[127.0.0.1]:%s %s\n' "$ssh_port" "$host_key" > "$scratch/known_hosts"
  for _ in {1..20}; do
    if ssh -o BatchMode=yes -o ConnectTimeout=2 -o IdentitiesOnly=yes \
      -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$scratch/known_hosts" \
      -i "$scratch/client_key" -p "$ssh_port" gavel@127.0.0.1 gavel-version >/dev/null 2>&1; then
      return
    fi
    sleep 1
  done
  echo 'Gavel SSH runner did not complete the version handshake' >&2
  return 1
}

cp -R "$fixture_dir" "$scratch/checkout"
docker run --pull=never --rm --user "$(id -u):$(id -g)" --env HOME=/tmp \
  --mount "type=bind,source=$scratch/checkout/web,target=/project" --workdir /project \
  --entrypoint pnpm "$image" install --lockfile-only --ignore-scripts

cd "$scratch/checkout"
git init -q --initial-branch=main
git add -- .
git -c user.name='Runner Smoke' -c user.email=runner@example.com commit -qm 'Add runner smoke fixtures'
printf '.gavel.yaml\n' >> .git/info/exclude

start_ssh
printf 'remote:\n  runners:\n    builder:\n      url: ssh://gavel@127.0.0.1:%s/smoke\n      identity: "%s/client_key"\n      knownHosts: "%s/known_hosts"\n' \
  "$ssh_port" "$scratch" "$scratch" > .gavel.yaml
export GAVEL_DB=off
"$scratch/gavel" remote status builder
"$scratch/gavel" test --remote=builder --framework go --no-progress
"$scratch/gavel" test --remote=builder --framework vitest --no-progress
"$scratch/gavel" lint --remote=builder --linters ruff --no-progress

docker rm --force "$runner" >/dev/null
runner=''
start_ssh
docker exec "$runner" sh -ec '
  test -f "$HOME/.gavel/ssh_host_key"
  test -d "$HOME/.gavel/repos/smoke.git"
  test -n "$(ls -A "$HOME/.cache/go-build")"
'
docker rm --force "$runner" >/dev/null
runner=''

token=$(openssl rand -hex 32)
printf '%s\n' "$token" > "$scratch/token"
chmod 0644 "$scratch/token"
runner=$(docker run --pull=never --detach --init --publish 127.0.0.1::8022 \
  --mount "$state_mount" \
  --mount "type=bind,source=$scratch/token,target=/run/gavel/http-token,readonly" \
  "$image" ssh serve --no-ssh --http-listen 0.0.0.0:8022 --http-token-file /run/gavel/http-token)
http_address=$(docker port "$runner" 8022/tcp)
http_url="http://$http_address/http-smoke.git"
http_status=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --connect-timeout 2 --max-time 5 --retry 20 --retry-all-errors --retry-delay 1 --retry-max-time 25 \
  "$http_url/info/refs?service=git-receive-pack")
if [[ $http_status != 401 ]]; then
  echo "Expected HTTP 401 without the push token, got $http_status" >&2
  exit 1
fi
result=$(git -c "http.extraHeader=Authorization: Bearer $token" push \
  -o gavel.kind=lint -o gavel.linters=ruff -o gavel.gate=true "$http_url" HEAD:refs/heads/main 2>&1) || {
  printf '%s\n' "$result" >&2
  exit 1
}
printf '%s\n' "$result"
printf '%s\n' "$result" |
  jq -eR 'select(contains("gavel-result ")) | split("gavel-result ")[1] | fromjson | .status == "passed"'
