# Gavel remote builder

The `flanksource/base-image-gavel-runner` image runs Gavel test and lint jobs sent by a client. It includes Gavel's external linters, Go, Node with Corepack, pnpm, Bun, Python with uv, Git from the git-core PPA, the GitHub CLI, the Claude Code, Codex and Gemini CLIs with tsx and the Claude Agent SDK for sandbox agent jobs, Playwright's system libraries, and tools that GitHub Actions jobs often need, such as zstd, Git LFS, psql and kubectl. It runs as uid 1000 in `/workspace`. Gavel's preparation step uses `deps use` to provision versions from the pushed checkout and installs any Playwright browsers the checkout requests.

Build from the repository root or pull `flanksource/base-image-gavel-runner:<release-tag>` from Docker Hub.

```sh
docker build -f Dockerfile.gavel-runner -t gavel-remote-builder:dev .
```

`DEPS_VERSION`, `GAVEL_VERSION`, and `PNPM_VERSION` are build arguments. The image defaults to pnpm 11.22.0, which Gavel and UIR pin. Set `PNPM_VERSION` when your checkout pins another pnpm 11 version and you are using a Gavel release that embeds deps prior to 1.0.57.

`CLAUDE_AGENT_SDK_VERSION` must be exactly the version pinned by the Captain release your Gavel embeds. The SDK is in `/opt/captain/claude-agent`, which Captain uses whatever the job's `HOME` is. Captain installs the SDK from npm when the version differs. Older Captain releases only look in `~/.cache/captain/claude-agent`. The image links the SDK there for `/home/gavel`, but a `/home/gavel` volume created from an older image doesn't have the link.

## SSH

Mount an authorized-keys file containing the clients' public keys. The container runs as UID 1000 and must be able to read the file. The named volume retains the SSH host key, bare repositories, and dependency caches across container replacements.

```sh
docker volume create gavel-runner-state
docker run --rm --mount type=volume,source=gavel-runner-state,target=/home/gavel \
  gavel-remote-builder:dev ssh host-key
docker run --init --detach --name gavel-runner --publish 2222:2222 \
  --mount type=volume,source=gavel-runner-state,target=/home/gavel \
  --mount "type=bind,source=$PWD/authorized_keys,target=/run/gavel/authorized_keys,readonly" \
  gavel-remote-builder:dev
```

Add the public host key printed by `ssh host-key` to the client's `~/.ssh/known_hosts` with the prefix `[builder.example.com]:2222`. Add a runner to the client's `~/.gavel.yaml`.

```yaml
remote:
  runners:
    builder:
      url: ssh://gavel@builder.example.com:2222/my-repo
      identity: ~/.ssh/id_ed25519
```

```sh
gavel remote status builder
gavel test --remote=builder
gavel lint --remote=builder
```

## GitHub Actions

gavel-proxy can [run GitHub Actions jobs](https://github.com/flanksource/gavel-proxy/blob/main/docs/site/src/content/docs/guides/github-actions.md) in this image. It adds GitHub's runner itself. Jobs have no root and another `HOME`, so `sudo`, Docker, `container:` and `services:` don't work, and tools must be in the image.

To use the image for a `container:` job on GitHub's hosted runners, set the user that owns the job's files there:

```yaml
container:
  image: flanksource/base-image-gavel-runner:<release-tag>
  options: --user 1001
```

## HTTP behind a proxy

To use a TLS-terminating proxy, put the runner on the proxy's Docker network. Mount a bearer-token file readable by UID 1000 and configure the proxy to authenticate pushes, inject the token on Git requests, preserve `Host`, and set `X-Forwarded-Proto: https`. Forward `/_gavel/runs/` with the run's own authorization. Set the client's runner URL to `https://builder.example.com/my-repo.git` and configure Git credentials for the proxy.

```sh
docker run --init --detach --name gavel-runner --network proxy \
  --mount type=volume,source=gavel-runner-state,target=/home/gavel \
  --mount "type=bind,source=$PWD/http-token,target=/run/gavel/http-token,readonly" \
  gavel-remote-builder:dev ssh serve --no-ssh --http-listen 0.0.0.0:8022 \
  --http-token-file /run/gavel/http-token --public-url https://builder.example.com
```
