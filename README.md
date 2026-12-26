# Tutorial resources for: Deploy self-hosted CI/CD runners and agents with Azure Container Apps jobs

See the [tutorial](https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs) for more information.


## Images

Two images, published to Docker Hub and GHCR for `linux/amd64` and `linux/arm64`:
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

### Limits on Azure Container Apps

There is no Docker daemon and no privileged mode, so `docker build`, `container:` / `services:` jobs,
Docker container actions and Testcontainers do not work on these agents.
Build images with `az acr build` or `dotnet publish -t:PublishContainer` instead.
