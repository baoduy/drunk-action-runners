# azure-devops-runner

Self-hosted **Azure Pipelines agent** for Azure Container Apps jobs (or any container host).
Each container registers one agent, runs **one job**, unregisters and exits, so every job gets a clean machine.

- Registries: `baoduy/azure-devops-runner` (Docker Hub), `ghcr.io/baoduy/azure-devops-runner`
- Platforms: `linux/amd64`, `linux/arm64`
- Base: `ubuntu:24.04` with the latest Azure Pipelines agent baked in (checksum-verified), rebuilt monthly
- Source: https://github.com/baoduy/drunk-action-runners

## Tags

Every tag includes the Azure CLI, GitHub CLI (`gh`), git, jq, curl, zip/unzip, ssh, python3, tzdata and
passwordless `sudo` (a job can `sudo apt-get install` anything missing).

| Tag | Adds | `RUNNER_FLAVOR` capability |
|-----|------|----------------------------|
| `latest`, `<ver>` | nothing extra | `base` |
| `nodejs`, `nodejs-<ver>` | Node.js 26 LTS, npm, pnpm | `nodejs` |
| `dotnet`, `dotnet-<ver>` | .NET 10 LTS SDK (writable, so `UseDotNet` can add more) | `dotnet` |
| `pulumi`, `pulumi-<ver>` | everything in `nodejs` + Pulumi CLI, helm, kubectl, kubelogin | `pulumi` |

Pick a flavor in a pipeline with its pool, or with a demand when flavors share a pool:

```yaml
pool:
  name: my-pool
  demands: RUNNER_FLAVOR -equals pulumi
```

## Environment variables

| Variable | Required | Description |
|----------|----------|-------------|
| `AZP_URL` | yes | Organization URL, e.g. `https://dev.azure.com/<org>`. |
| `AZP_TOKEN` | one of these three | PAT with `Agent Pools: Read & manage`. Hidden from pipeline jobs. |
| `AZP_TOKEN_FILE` | one of these three | Path to a file holding the PAT, used instead of `AZP_TOKEN`. |
| `AZP_MANAGED_IDENTITY` | one of these three | Sign in with the container's managed identity instead of a PAT: `system`, or a user-assigned identity's client ID. See below. |
| `AZP_POOL` | no | Agent pool name. Default: `Default`. |
| `AZP_AGENT_NAME` | no | Agent name. Default: the container hostname. |
| `AZP_WORK` | no | Work directory. Default: `/azp/_work`. |
| `AZP_PLACEHOLDER` | no | Set to `1` to register the agent and exit without running a job, leaving it in the pool so KEDA can scale from zero. |

The container exits with an `error: missing ...` message when a required one is absent.
`RUNNER_FLAVOR` is set by the image (and becomes an agent capability); don't override it.

## Quick start (local test)

```bash
docker run --rm \
  -e AZP_URL=https://dev.azure.com/<org> \
  -e AZP_TOKEN=<pat> \
  -e AZP_POOL=<pool> \
  baoduy/azure-devops-runner:nodejs
```

## Azure Container Apps job

Azure DevOps won't queue a job to a pool with no agents, so first register a placeholder agent once:

```bash
az containerapp job create -n azp-placeholder -g <resource-group> --environment <aca-environment> \
  --trigger-type Manual --replica-timeout 300 --replica-retry-limit 0 \
  --replica-completion-count 1 --parallelism 1 \
  --image baoduy/azure-devops-runner:latest --cpu 2.0 --memory 4Gi \
  --secrets "personal-access-token=<pat>" \
  --env-vars "AZP_TOKEN=secretref:personal-access-token" "AZP_URL=https://dev.azure.com/<org>" \
    "AZP_POOL=<pool>" "AZP_PLACEHOLDER=1" "AZP_AGENT_NAME=placeholder-agent"
az containerapp job start -n azp-placeholder -g <resource-group>
```

Then the event-driven job. The KEDA `azure-pipelines` scale rule starts a container per queued job:

```bash
az containerapp job create -n azp-agent-nodejs -g <resource-group> --environment <aca-environment> \
  --trigger-type Event --replica-timeout 1800 --replica-retry-limit 0 \
  --replica-completion-count 1 --parallelism 1 \
  --min-executions 0 --max-executions 10 --polling-interval 30 \
  --image baoduy/azure-devops-runner:nodejs --cpu 2.0 --memory 4Gi \
  --secrets "personal-access-token=<pat>" "organization-url=https://dev.azure.com/<org>" \
  --env-vars "AZP_TOKEN=secretref:personal-access-token" "AZP_URL=secretref:organization-url" "AZP_POOL=<pool>" \
  --scale-rule-name azure-pipelines --scale-rule-type azure-pipelines \
  --scale-rule-metadata "poolName=<pool>" "targetPipelinesQueueLength=1" \
  --scale-rule-auth "personalAccessToken=personal-access-token" "organizationURL=organization-url"
```

Run one job per flavor and make its scale rule match the flavor, otherwise the wrong job starts (or none):

- Simplest: one agent pool per flavor (`AZP_POOL` + the rule's `poolName`).
- Shared pool: register a placeholder per flavor (run the placeholder job with each flavor's image) and add
  `demands=RUNNER_FLAVOR -equals <flavor>` to each rule's metadata.

See the Microsoft tutorial for the full walkthrough:
https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs

## Managed identity instead of a PAT (optional)

No PAT to rotate and no secret to store. The agent gets an Azure DevOps token from the Container Apps
identity endpoint at startup, and a fresh one before it unregisters.

1. Assign a system- or user-assigned managed identity to the Container Apps job.
2. In Azure DevOps, add that identity to the organization (Organization settings → Users).
3. In the agent pool (Organization settings → Agent pools → your pool → Security), give the identity the **Administrator** role so it can register and remove agents.
4. Set `AZP_MANAGED_IDENTITY=system`, or the identity's client ID for a user-assigned identity, and leave `AZP_TOKEN` unset.

The KEDA `azure-pipelines` scale rule authenticates on its own, so give it its own credentials.
Pipeline jobs on the agent can also request tokens as this identity, so grant it only what your pipelines may use.

## Limits on Azure Container Apps

There is no Docker daemon and no privileged mode, so `docker build`, container jobs and Testcontainers
do not work. Build images with `az acr build` or `dotnet publish -t:PublishContainer` instead.

## Build locally

```bash
docker buildx build -f Dockerfile.azure-pipelines --target pulumi .
```
