# Tutorial resources for: Deploy self-hosted CI/CD runners and agents with Azure Container Apps jobs

See the [tutorial](https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs) for more information.


## Images

Usage guide per image (also shown as the Docker Hub overview):
[github-actions-runner](github-actions-runner/README.md) ·
[azure-devops-runner](azure-pipelines-agent/README.md) ·
[multica-agent](multica-agent/README.md)

Runner images, published to Docker Hub and GHCR for `linux/amd64` and `linux/arm64`:
`azure-devops-runner` (Azure Pipelines agent) and `github-actions-runner` (GitHub Actions runner).
Every flavor has the Azure CLI, GitHub CLI (`gh`), git, jq, curl, zip/unzip, ssh, python3, tzdata,
and passwordless `sudo` for the runner user (so a job can `sudo apt-get install` anything missing).

| Tag | Adds | Pick it in a pipeline |
|-----|------|-----------------------|
| `latest`, `<ver>` | Azure CLI only | default label / capability `RUNNER_FLAVOR=base` |
| `nodejs`, `nodejs-<ver>` | Node.js 26 LTS, npm, pnpm | `runs-on: [self-hosted, nodejs]` · demand `RUNNER_FLAVOR -equals nodejs` |
| `dotnet`, `dotnet-<ver>` | .NET 10 LTS SDK (runner-writable, so setup-dotnet / UseDotNet can add more) | `runs-on: [self-hosted, dotnet]` · demand `RUNNER_FLAVOR -equals dotnet` |
| `pulumi`, `pulumi-<ver>` | everything in `nodejs` + Pulumi CLI, helm, kubectl, kubelogin (deployment image) | `runs-on: [self-hosted, pulumi]` · demand `RUNNER_FLAVOR -equals pulumi` |

Every build (including the monthly schedule) installs the latest Pulumi, helm, kubectl, kubelogin, Azure CLI, `gh`,
GitHub runner and Azure Pipelines agent, the newest Node 26.x and .NET 10.x, all checksum-verified.
Node / .NET lines are set in [tools/install.sh](tools/install.sh); local builds use the runner and agent defaults
in the Dockerfiles. The Azure Pipelines agent is baked in and still self-updates when Azure DevOps requires it.
GitHub runners take labels from `RUNNER_LABELS` (default: the flavor).

Run one Container Apps job per flavor and make its KEDA scale rule match the flavor, otherwise the wrong job starts (or none):

- GitHub (`github-runner` scaler): set `labels: <flavor>` in the scale rule metadata.
- Azure DevOps (`azure-pipelines` scaler): simplest is one agent pool per flavor (`AZP_POOL` + the rule's `poolName`).
  In a shared pool, register each flavor once with `AZP_PLACEHOLDER=1` and set the rule's `demands: RUNNER_FLAVOR -equals <flavor>`.

Local build: `docker buildx build -f Dockerfile.github --target pulumi .`

## Environment variables

Set these on the container (store the tokens as Container Apps secrets). The container exits with
`error: missing <VAR> environment variable` when a required one is absent.

### GitHub Actions runner (`github-actions-runner`)

| Variable | Required | Description |
|----------|----------|-------------|
| `GITHUB_PAT` | yes | PAT used to request a runner registration token. Fine-grained: repo `Administration: read & write` (or org `Self-hosted runners: read & write`). Removed from the environment before the runner starts. |
| `GH_URL` | yes | Where the runner registers: `https://github.com/<owner>/<repo>` or `https://github.com/<org>`. |
| `REGISTRATION_TOKEN_API_URL` | yes | Must match `GH_URL`: `https://api.github.com/repos/<owner>/<repo>/actions/runners/registration-token` or `https://api.github.com/orgs/<org>/actions/runners/registration-token`. |
| `RUNNER_LABELS` | no | Comma-separated runner labels. Default: the image flavor (`base`, `nodejs`, `dotnet`, `pulumi`). |

### Azure Pipelines agent (`azure-devops-runner`)

| Variable | Required | Description |
|----------|----------|-------------|
| `AZP_URL` | yes | Organization URL, e.g. `https://dev.azure.com/<org>`. |
| `AZP_TOKEN` | one of these three | PAT with `Agent Pools: Read & manage`. Hidden from pipeline jobs. |
| `AZP_TOKEN_FILE` | one of these three | Path to a file holding the PAT, used instead of `AZP_TOKEN`. |
| `AZP_MANAGED_IDENTITY` | one of these three | Sign in with the job's managed identity instead of a PAT: `system`, or a user-assigned identity's client ID. See below. |
| `AZP_POOL` | no | Agent pool name. Default: `Default`. |
| `AZP_AGENT_NAME` | no | Agent name. Default: the container hostname. |
| `AZP_WORK` | no | Work directory. Default: `/azp/_work`. |
| `AZP_PLACEHOLDER` | no | Set to `1` to register the agent and exit without running a job, leaving it in the pool so KEDA can scale from zero. |

#### Managed identity instead of a PAT (optional)

No PAT to rotate and no secret to store. The agent gets an Azure DevOps token from the Container Apps
identity endpoint at startup, and a fresh one before it unregisters.

1. Assign a system- or user-assigned managed identity to the Container Apps job.
2. In Azure DevOps, add that identity to the organization (Organization settings → Users).
3. In the agent pool (Organization settings → Agent pools → your pool → Security), give the identity the **Administrator** role so it can register and remove agents.
4. Set `AZP_MANAGED_IDENTITY=system`, or the identity's client ID for a user-assigned identity, and leave `AZP_TOKEN` unset.

The KEDA `azure-pipelines` scale rule authenticates on its own, so give it its own credentials.
Pipeline jobs on the agent can also request tokens as this identity, so grant it only what your pipelines may use.

`RUNNER_FLAVOR` is set by each image (and becomes an Azure DevOps agent capability); don't override it.

### Multica agent (`multica-agent`)

A long-running [Multica](https://github.com/multica-ai/multica) agent daemon for Azure and Cloudflare work, on
`node:26-bookworm-slim` with the Azure CLI, Cloudflare `wrangler`, Claude Code (the agent CLI the daemon runs),
git, jq, ssh, `npm`/`npx`, `python3`/`uv`/`uvx` (for MCP servers) and `multica`. At start it logs in with `MULTICA_TOKEN`, removes it from the environment and runs
`multica daemon start --foreground`. Tags: `latest`, `<ver>`. Local build: `docker buildx build -f Dockerfile.multica .`

Deploy it as a Container App (not a job) with min replicas 1, since the daemon polls Multica for work.

| Variable | Required | Description |
|----------|----------|-------------|
| `MULTICA_TOKEN` | yes | Multica personal access token (`mul_...`, Settings → API Tokens). Removed from the environment before the daemon starts. |
| `ANTHROPIC_API_KEY` | yes (or `CLAUDE_CODE_OAUTH_TOKEN`) | Lets Claude Code run the tasks. |
| `MULTICA_SERVER_URL` / `MULTICA_APP_URL` | no | Self-hosted Multica. Default: Multica Cloud. |
| `MULTICA_DAEMON_ID` | no | Set a stable value so a restarted replica reuses its runtime instead of registering a new one. |
| `MULTICA_DAEMON_MAX_CONCURRENT_TASKS` | no | Default 20; lower it to fit the replica's CPU and memory. |
| `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` | for Cloudflare work | Used by `wrangler`. |
| `AZURE_CLIENT_ID` etc. | for Azure work | Sign in the way your tasks expect, e.g. `az login --identity` with the app's managed identity. |

### Limits on Azure Container Apps

There is no Docker daemon and no privileged mode, so `docker build`, `container:` / `services:` jobs,
Docker container actions and Testcontainers do not work on these agents.
Build images with `az acr build` or `dotnet publish -t:PublishContainer` instead.
