#!/bin/bash
# Installs CI toolchains into a runner image. Shared by both Dockerfiles.
# Usage: install.sh base|nodejs|dotnet|pulumi|kube|multica ...   (run as root)
# Unpinned tools resolve to their latest release, so every rebuild picks up new versions.
set -euo pipefail

NODE_MAJOR=26          # current Node.js LTS line; newest 26.x on each build
DOTNET_CHANNEL=10.0    # .NET LTS; also the default SDK for repos without global.json

arch="$(dpkg --print-architecture)"   # amd64 | arm64
xarch="${arch/amd64/x64}"             # node, pulumi name it x64

tmp="$(mktemp -d)"
cd "$tmp"

for tool in "$@"; do
  case "$tool" in
    base)
      # Same package set in both images; apt skips what the GitHub runner image already has.
      # libicu74 matches ubuntu 24.04 (noble); bump it with the base image.
      export DEBIAN_FRONTEND=noninteractive
      apt-get update
      apt-get install -y --no-install-recommends ca-certificates curl
      install -d -m 0755 /etc/apt/keyrings
      # Keys stored as downloaded (armored / binary) so gnupg is not needed.
      curl -fsSL https://packages.microsoft.com/keys/microsoft.asc -o /etc/apt/keyrings/microsoft.asc
      curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli.gpg
      codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
      echo "deb [arch=$arch signed-by=/etc/apt/keyrings/microsoft.asc] https://packages.microsoft.com/repos/azure-cli/ $codename main" \
        > /etc/apt/sources.list.d/azure-cli.list
      echo "deb [arch=$arch signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list
      apt-get update
      apt-get upgrade -y   # base image packages too, not only what is installed below
      apt-get install -y --no-install-recommends \
        azure-cli gh git iputils-ping jq libatomic1 libicu74 lsb-release \
        openssh-client python3 sudo tzdata unzip xz-utils zip
      apt-get purge -y --auto-remove
      apt-get clean
      rm -rf /var/lib/apt/lists/* /usr/share/doc/* /usr/share/man/*
      find /opt/az -name '__pycache__' -type d -prune -exec rm -rf {} +
      ;;
    nodejs)
      base="https://nodejs.org/dist/latest-v${NODE_MAJOR}.x"
      curl -fsSLO "$base/SHASUMS256.txt"
      file="$(grep -oE "node-v[0-9.]+-linux-${xarch}\.tar\.xz$" SHASUMS256.txt)"
      curl -fsSLO "$base/$file"
      grep " ${file}\$" SHASUMS256.txt | sha256sum -c -
      tar -xJf "$file" -C /usr/local --strip-components=1 --no-same-owner \
        --exclude='*.md' --exclude=LICENSE
      # Node 25+ no longer bundles corepack, so pnpm comes from npm.
      npm install -g --prefix /usr/local pnpm   # not the user prefix set in the Dockerfile
      npm cache clean --force
      ;;
    dotnet)
      curl -fsSL https://dot.net/v1/dotnet-install.sh -o dotnet-install.sh
      bash dotnet-install.sh --channel "$DOTNET_CHANNEL" --install-dir "${DOTNET_ROOT:?}"
      ln -sf "$DOTNET_ROOT/dotnet" /usr/local/bin/dotnet
      ;;
    pulumi)
      ver="$(curl -fsSL https://www.pulumi.com/latest-version)"
      file="pulumi-v${ver}-linux-${xarch}.tar.gz"
      curl -fsSLO "https://get.pulumi.com/releases/sdk/$file"
      curl -fsSL "https://github.com/pulumi/pulumi/releases/download/v${ver}/pulumi-${ver}-checksums.txt" \
        | grep " ${file}\$" | sha256sum -c -
      # Ships pulumi plus the pulumi-language-* hosts; plugins are fetched per project.
      tar -xzf "$file" -C /usr/local/bin --strip-components=1 --no-same-owner
      ;;
    kube)
      # helm, kubectl and kubelogin (AAD auth for AKS) for helm / kubectl deploy steps.
      ver="$(curl -fsSL https://get.helm.sh/helm-latest-version)"
      file="helm-${ver}-linux-${arch}.tar.gz"
      curl -fsSLO "https://get.helm.sh/$file"
      echo "$(curl -fsSL "https://get.helm.sh/$file.sha256sum" | cut -d' ' -f1)  $file" | sha256sum -c -
      tar -xzf "$file" -C /usr/local/bin --strip-components=1 --no-same-owner "linux-${arch}/helm"

      ver="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
      curl -fsSLO "https://dl.k8s.io/release/${ver}/bin/linux/${arch}/kubectl"
      echo "$(curl -fsSL "https://dl.k8s.io/release/${ver}/bin/linux/${arch}/kubectl.sha256")  kubectl" | sha256sum -c -
      install -m 0755 kubectl /usr/local/bin/kubectl

      file="kubelogin-linux-${arch}.zip"
      curl -fsSLO "https://github.com/Azure/kubelogin/releases/latest/download/$file"
      echo "$(curl -fsSL "https://github.com/Azure/kubelogin/releases/latest/download/$file.sha256" | cut -d' ' -f1)  $file" | sha256sum -c -
      unzip -q "$file"
      install -m 0755 "bin/linux_${arch}/kubelogin" /usr/local/bin/kubelogin
      ;;
    multica)
      # Multica agent daemon CLI. Latest tag from the release redirect (no API rate limit).
      tag="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/multica-ai/multica/releases/latest)"
      tag="${tag##*/}"
      file="multica-cli-${tag#v}-linux-${arch}.tar.gz"
      curl -fsSLO "https://github.com/multica-ai/multica/releases/download/$tag/$file"
      curl -fsSL "https://github.com/multica-ai/multica/releases/download/$tag/checksums.txt" \
        | grep " ${file}\$" | sha256sum -c -
      tar -xzf "$file" -C /usr/local/bin --no-same-owner multica
      ;;
    *)
      echo 1>&2 "usage: $0 base|nodejs|dotnet|pulumi|kube|multica ..."
      exit 1
      ;;
  esac
done

cd / && rm -rf "$tmp"
