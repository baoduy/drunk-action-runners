#!/bin/bash
set -e

if [ -z "$AZP_URL" ]; then
  echo 1>&2 "error: missing AZP_URL environment variable"
  exit 1
fi

if [ -z "$AZP_TOKEN_FILE" ]; then
  if [ -z "$AZP_TOKEN" ]; then
    echo 1>&2 "error: missing AZP_TOKEN environment variable"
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
  # If $AZP_PLACEHOLDER is set, skip cleanup
  if [ -n "$AZP_PLACEHOLDER" ]; then
    echo 'Running in placeholder mode, skipping cleanup'
    return
  fi
  # .agent exists only once config.sh registered the agent; nothing to remove before that.
  if [ -e .agent ]; then
    print_header "Cleanup. Removing Azure Pipelines agent..."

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

# Keep the real exit code so a failed registration fails the ACA job execution.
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

trap 'cleanup; exit 0' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# If $AZP_PLACEHOLDER is set, skipping running the agent
if [ -n "$AZP_PLACEHOLDER" ]; then
  echo 'Running in placeholder mode, skipping running the agent'
else
  # run-docker.sh is the container launcher: it re-runs the agent after a self-update
  # (exit code 3/4). --once shuts the agent down after one job.
  ./run-docker.sh --once & wait $!
fi