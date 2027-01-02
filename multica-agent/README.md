# multica-agent

A long-running [Multica](https://github.com/multica-ai/multica) agent daemon for Azure and Cloudflare work.
It polls Multica for tasks and runs them with Claude Code.

- Registries: `baoduy/multica-agent` (Docker Hub), `ghcr.io/baoduy/multica-agent`
- Platforms: `linux/amd64`, `linux/arm64`
- Base: `node:26-bookworm-slim`, rebuilt monthly with the latest packages
- Includes: `multica`, Claude Code, Azure CLI, Cloudflare `wrangler`, git, jq, ssh,
  `npm`/`npx` and `python3`/`uv`/`uvx` for Node and Python MCP servers
- Tags: `latest`, `<ver>`
- Source: https://github.com/baoduy/drunk-action-runners

At start it logs in with `MULTICA_TOKEN`, removes the token from the environment and runs
`multica daemon start --foreground`. Extra container arguments are passed to that command.

## Environment variables

| Variable | Required | Description |
|----------|----------|-------------|
| `MULTICA_TOKEN` | yes | Multica personal access token (`mul_...`, Settings → API Tokens). Removed from the environment before the daemon starts. |
| `ANTHROPIC_API_KEY` | yes (or `CLAUDE_CODE_OAUTH_TOKEN`) | Lets Claude Code run the tasks. |
| `MULTICA_SERVER_URL` / `MULTICA_APP_URL` | no | Self-hosted Multica. Default: Multica Cloud. |
| `MULTICA_DAEMON_ID` | no | Set a stable value so a restarted replica reuses its runtime instead of registering a new one. |
| `MULTICA_DAEMON_MAX_CONCURRENT_TASKS` | no | Default 20; lower it to fit the container's CPU and memory. |
| `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` | for Cloudflare work | Used by `wrangler`. |
| `AZURE_CLIENT_ID` etc. | for Azure work | Sign in the way your tasks expect, e.g. `az login --identity` with the app's managed identity. |

## Quick start

```bash
docker run -d --name multica-agent --restart unless-stopped \
  -e MULTICA_TOKEN=mul_xxx \
  -e ANTHROPIC_API_KEY=sk-ant-xxx \
  -e MULTICA_DAEMON_ID=my-agent-1 \
  baoduy/multica-agent:latest
```

The runtime appears in Multica once the daemon connects; `docker logs -f multica-agent` shows its output.

## Azure Container Apps

Deploy it as a Container App (not a job) with one always-on replica, since the daemon polls for work:

```bash
az containerapp create -n multica-agent -g <resource-group> --environment <aca-environment> \
  --image baoduy/multica-agent:latest --cpu 2.0 --memory 4Gi \
  --min-replicas 1 --max-replicas 1 \
  --secrets "multica-token=mul_xxx" "anthropic-key=sk-ant-xxx" \
  --env-vars "MULTICA_TOKEN=secretref:multica-token" "ANTHROPIC_API_KEY=secretref:anthropic-key" \
    "MULTICA_DAEMON_ID=multica-agent-aca"
```

For Azure tasks, assign the app a managed identity (`--system-assigned`) and grant it only the roles
your tasks need.

## Build locally

```bash
docker buildx build -f Dockerfile.multica .
```
