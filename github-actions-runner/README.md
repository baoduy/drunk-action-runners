# github-actions-runner

Ephemeral, self-hosted **GitHub Actions runner** for Azure Container Apps jobs (or any container host).
Each container registers one runner, runs **one job**, then exits, so every job gets a clean machine.

- Registries: `baoduy/github-actions-runner` (Docker Hub), `ghcr.io/baoduy/github-actions-runner`
- Platforms: `linux/amd64`, `linux/arm64`
- Base: the official `ghcr.io/actions/actions-runner`, rebuilt monthly with the latest runner and tools
- Source: https://github.com/baoduy/drunk-action-runners

## Tags

Every tag includes the Azure CLI, GitHub CLI (`gh`), git, jq, curl, zip/unzip, ssh, python3, tzdata and
passwordless `sudo` (a job can `sudo apt-get install` anything missing).

| Tag | Adds | Default runner label |
|-----|------|----------------------|
| `latest`, `<ver>` | nothing extra | `base` |
| `nodejs`, `nodejs-<ver>` | Node.js 26 LTS, npm, pnpm | `nodejs` |
| `dotnet`, `dotnet-<ver>` | .NET 10 LTS SDK (writable, so `actions/setup-dotnet` can add more) | `dotnet` |
| `pulumi`, `pulumi-<ver>` | everything in `nodejs` + Pulumi CLI, helm, kubectl, kubelogin | `pulumi` |

Pick a flavor in a workflow with its label:

```yaml
jobs:
  deploy:
    runs-on: [self-hosted, pulumi]
```

## Environment variables

| Variable | Required | Description |
|----------|----------|-------------|
| `GITHUB_PAT` | yes | PAT used to request a runner registration token. Fine-grained: repo `Administration: read & write` (or org `Self-hosted runners: read & write`). Removed from the environment before the runner starts. |
| `GH_URL` | yes | Where the runner registers: `https://github.com/<owner>/<repo>` or `https://github.com/<org>`. |
| `REGISTRATION_TOKEN_API_URL` | yes | Must match `GH_URL`: `https://api.github.com/repos/<owner>/<repo>/actions/runners/registration-token` or `https://api.github.com/orgs/<org>/actions/runners/registration-token`. |
| `RUNNER_LABELS` | no | Comma-separated runner labels. Default: the image flavor. |

The container exits with `error: missing <VAR> environment variable` when a required one is absent.
`RUNNER_FLAVOR` is set by the image; don't override it.

## Quick start (local test)

```bash
docker run --rm \
  -e GITHUB_PAT=<pat> \
  -e GH_URL=https://github.com/<owner>/<repo> \
  -e REGISTRATION_TOKEN_API_URL=https://api.github.com/repos/<owner>/<repo>/actions/runners/registration-token \
  baoduy/github-actions-runner:nodejs
```

The runner shows up under the repo's **Settings → Actions → Runners**, takes one queued job with the
`nodejs` label and exits.

## Azure Container Apps job

Run one event-driven job per flavor. The KEDA `github-runner` scale rule starts a container per queued
job; its `labels` must match the flavor, otherwise the wrong job starts (or none).

```bash
az containerapp job create -n gh-runner-nodejs -g <resource-group> --environment <aca-environment> \
  --trigger-type Event --replica-timeout 1800 --replica-retry-limit 0 \
  --replica-completion-count 1 --parallelism 1 \
  --min-executions 0 --max-executions 10 --polling-interval 30 \
  --image baoduy/github-actions-runner:nodejs --cpu 2.0 --memory 4Gi \
  --secrets "personal-access-token=<pat>" \
  --env-vars "GITHUB_PAT=secretref:personal-access-token" \
    "GH_URL=https://github.com/<owner>/<repo>" \
    "REGISTRATION_TOKEN_API_URL=https://api.github.com/repos/<owner>/<repo>/actions/runners/registration-token" \
  --scale-rule-name github-runner --scale-rule-type github-runner \
  --scale-rule-metadata "githubAPIURL=https://api.github.com" "owner=<owner>" "runnerScope=repo" \
    "repos=<repo>" "targetWorkflowQueueLength=1" "labels=nodejs" \
  --scale-rule-auth "personalAccessToken=personal-access-token"
```

See the Microsoft tutorial for the full walkthrough:
https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs

## Limits on Azure Container Apps

There is no Docker daemon and no privileged mode, so `docker build`, `container:` / `services:` jobs,
Docker container actions and Testcontainers do not work. Build images with `az acr build` or
`dotnet publish -t:PublishContainer` instead.

## Build locally

```bash
docker buildx build -f Dockerfile.github --target pulumi .
```
