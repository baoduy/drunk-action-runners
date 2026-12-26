#!/bin/bash
set -e

if [ -z "$AZP_URL" ]; then
  echo 1>&2 "error: missing AZP_URL environment variable"
  exit 1
fi

# Writes an Azure DevOps token from the container's managed identity to $AZP_TOKEN_FILE.
# AZP_MANAGED_IDENTITY: "system", or the client ID of a user-assigned identity.
fetch_mi_token() {
  # shortcut: Container Apps / App Service identity endpoint only; add IMDS (169.254.169.254) to run on VMs or AKS.
  if [ -z "$IDENTITY_ENDPOINT" ] || [ -z "$IDENTITY_HEADER" ]; then
    echo 1>&2 "error: AZP_MANAGED_IDENTITY is set but no managed identity is assigned to this container"
    return 1
  fi
  local client_id="" token
  if [ "$AZP_MANAGED_IDENTITY" != "system" ]; then
    client_id="&client_id=$AZP_MANAGED_IDENTITY"
  fi
  # 499b84ac-... is Azure DevOps' Entra resource ID.
  token=$(curl -fsS -H "X-IDENTITY-HEADER: $IDENTITY_HEADER" \
    "$IDENTITY_ENDPOINT?resource=499b84ac-1321-427f-aa17-267ca6975798&api-version=2019-08-01$client_id" \
    | jq -r '.access_token')
  if [ -z "$token" ] || [ "$token" = "null" ]; then
    echo 1>&2 "error: could not get an Azure DevOps token from the managed identity"
    return 1
  fi
  (umask 077 && printf '%s' "$token" > "$AZP_TOKEN_FILE")
}

if [ -n "$AZP_MANAGED_IDENTITY" ]; then
  echo "Using managed identity ($AZP_MANAGED_IDENTITY) for Azure DevOps"
  AZP_TOKEN_FILE=/azp/.token
  fetch_mi_token
elif [ -z "$AZP_TOKEN_FILE" ]; then
  if [ -z "$AZP_TOKEN" ]; then
    echo 1>&2 "error: missing AZP_TOKEN (or AZP_MANAGED_IDENTITY) environment variable"
    exit 1
  fi

  AZP_TOKEN_FILE=/azp/.token
  (umask 077 && printf '%s' "$AZP_TOKEN" > "$AZP_TOKEN_FILE")
fi

unset AZP_TOKEN

if [ -n "$AZP_WORK" ]; then
  mkdir -p "$AZP_WORK"
fi

export AGENT_ALLOW_RUNASROOT="1"

cleanup() {
  # Run once: an INT/TERM trap calls this, then its exit would fire the EXIT trap again.
  trap '' EXIT
  # If $AZP_PLACEHOLDER is set, skip cleanup
  if [ -n "$AZP_PLACEHOLDER" ]; then
    echo 'Running in placeholder mode, skipping cleanup'
    return
  fi
  # .agent exists only once config.sh registered the agent; nothing to remove before that.
  if [ -e .agent ]; then
    print_header "Cleanup. Removing Azure Pipelines agent..."

    # The startup token may have expired during a long job.
    if [ -n "$AZP_MANAGED_IDENTITY" ] && ! fetch_mi_token; then
      echo 1>&2 "warning: token refresh failed; trying removal with the startup token"
    fi

    # If the agent has some running jobs, the configuration removal process will fail.
    # So, give it some time to finish the job.
    # shortcut: ~5 min cap; ACA kills the replica after its termination grace period anyway.
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
      ./config.sh remove --unattended --auth PAT --token "$(cat "$AZP_TOKEN_FILE")" && return

      echo "Retrying in 30 seconds... ($attempt/10)"
      sleep 30
    done
    echo 1>&2 "warning: could not remove agent registration; remove it from the pool manually"
  fi
}

print_header() {
  lightcyan='\033[1;36m'
  nocolor='\033[0m'
  echo -e "${lightcyan}$1${nocolor}"
}

# Let the agent ignore the token env variables
export VSO_AGENT_IGNORE=AZP_TOKEN,AZP_TOKEN_FILE

# The agent is baked into the image; download it only for an image built without it.
if [ -x ./config.sh ]; then
  print_header "1. Using the Azure Pipelines agent baked into the image"
else
  # The Azure DevOps package feed wants 'linux-x64' / 'linux-arm64' / 'linux-arm'.
  # Detect at runtime so no build arg has to be threaded through the image.
  case "$(uname -m)" in
    x86_64)  AZP_AGENT_PLATFORM=linux-x64 ;;
    aarch64) AZP_AGENT_PLATFORM=linux-arm64 ;;
    armv7l)  AZP_AGENT_PLATFORM=linux-arm ;;
    *)
      echo 1>&2 "error: unsupported architecture $(uname -m)"
      exit 1
      ;;
  esac

  print_header "1. Determining matching Azure Pipelines agent ($AZP_AGENT_PLATFORM)..."

  AZP_AGENT_PACKAGES=$(curl -LsS \
      -u "user:$(cat "$AZP_TOKEN_FILE")" \
      -H 'Accept:application/json;' \
      "$AZP_URL/_apis/distributedtask/packages/agent?platform=$AZP_AGENT_PLATFORM&top=1")

  AZP_AGENT_PACKAGE_LATEST_URL=$(echo "$AZP_AGENT_PACKAGES" | jq -r '.value[0].downloadUrl')

  if [ -z "$AZP_AGENT_PACKAGE_LATEST_URL" -o "$AZP_AGENT_PACKAGE_LATEST_URL" == "null" ]; then
    echo 1>&2 "error: could not determine a matching Azure Pipelines agent"
    echo 1>&2 "check that account '$AZP_URL' is correct and the token is valid for that account"
    exit 1
  fi

  print_header "2. Downloading and extracting Azure Pipelines agent..."
  echo "Agent package URL: $AZP_AGENT_PACKAGE_LATEST_URL"
  curl -fLsS "$AZP_AGENT_PACKAGE_LATEST_URL" | tar -xz & wait $!
fi

source ./env.sh

# Keep the real exit code so a failed registration or agent run fails the ACA job execution.
trap 'rc=$?; cleanup; exit $rc' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

print_header "3. Configuring Azure Pipelines agent..."

./config.sh --unattended \
  --agent "${AZP_AGENT_NAME:-$(hostname)}" \
  --url "$AZP_URL" \
  --auth PAT \
  --token "$(cat "$AZP_TOKEN_FILE")" \
  --pool "${AZP_POOL:-Default}" \
  --work "${AZP_WORK:-_work}" \
  --replace \
  --acceptTeeEula & wait $!

print_header "4. Running Azure Pipelines agent..."

# If $AZP_PLACEHOLDER is set, skipping running the agent
if [ -n "$AZP_PLACEHOLDER" ]; then
  echo 'Running in placeholder mode, skipping running the agent'
else
  # run-docker.sh is the container launcher: it re-runs the agent after a self-update
  # (exit code 3/4). --once shuts the agent down after one job.
  # Called via bash: the agent tarball ships run-docker.sh without the exec bit.
  bash ./run-docker.sh --once & wait $!
fi