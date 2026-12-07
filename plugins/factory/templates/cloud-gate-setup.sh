#!/usr/bin/env bash
# Cloud environment setup so a claude.ai cloud thread can run the repo's gate itself
# (FACTORY.md `projects.gate_host: cloud`), without the owner's Mac.
#
# Paste the body into the project's cloud environment setup script (Project settings),
# after whatever installs the factory plugin. Set the versions below to match the repo's
# CI, then check it once from a thread: run this, then FACTORY.md `commands.gate`.
#
# Why each step: the container's own Go and Node lag CI's, go.dev downloads are
# blocked by the proxy (the Go module proxy is not, so GOTOOLCHAIN fetches Go), and
# Docker is installed but its daemon is not started.
set -euo pipefail

# --- repo-specific: match CI -----------------------------------------------------
NODE_VERSION=24.23.0          # CI's Node major: tz data differs between majors
GO_TOOLCHAIN=go1.26.0         # or "none" to keep the container's Go
LINT_VERSION=v2.11.2          # golangci-lint, as the repo pins it; "none" to skip
OPENSPEC_VERSION=2.2.0        # OpenSpec CLI for `openspec validate`; "none" if the repo has no openspec/
NEEDS_DOCKER=true             # the gate starts containers (a dev database)
# ---------------------------------------------------------------------------------

if [ "$NEEDS_DOCKER" = true ] && ! docker info >/dev/null 2>&1; then
  (dockerd >/var/log/dockerd.log 2>&1 &)
  for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker info >/dev/null 2>&1 || { echo "cloud-gate-setup: dockerd did not start; see /var/log/dockerd.log" >&2; exit 1; }
fi

node_dir=/opt/node-$NODE_VERSION
if [ ! -x "$node_dir/bin/node" ]; then
  curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" -o /tmp/node.tar.xz
  mkdir -p "$node_dir" && tar -xJf /tmp/node.tar.xz -C "$node_dir" --strip-components=1
fi
export PATH=$node_dir/bin:$PATH

if [ "$GO_TOOLCHAIN" != none ]; then
  export GOTOOLCHAIN=$GO_TOOLCHAIN
  go version   # downloads the toolchain through the module proxy on first use
fi

if [ "$LINT_VERSION" != none ]; then
  GOBIN=/usr/local/bin go install "github.com/golangci/golangci-lint/v2/cmd/golangci-lint@${LINT_VERSION}"
fi

# Without a CLI on PATH, agents reach for `npx -y @fission-ai/openspec@latest`, and auto
# mode refuses running unpinned downloaded code (5 refusals in the week of 2026-11-30).
if [ "$OPENSPEC_VERSION" != none ]; then
  npm install -g --silent "@fission-ai/openspec@${OPENSPEC_VERSION}"
fi

# Every later shell in the session gets the same toolchain.
{
  echo "export PATH=$node_dir/bin:\$PATH"
  [ "$GO_TOOLCHAIN" = none ] || echo "export GOTOOLCHAIN=$GO_TOOLCHAIN"
} >/etc/profile.d/factory-gate.sh

echo "cloud-gate-setup: node $(node --version), $(go version 2>/dev/null | awk '{print $3}'), openspec $(openspec --version 2>/dev/null || echo none), docker $(docker info --format '{{.ServerVersion}}' 2>/dev/null || echo off)"
