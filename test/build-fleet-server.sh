#!/usr/bin/env bash
#
#   ./test/build-fleet-server.sh <output file>
#
#   Fleet only publishes its server for Linux. This builds the same release for
#   an Apple silicon Mac, from Fleet's source, so test/fleet-agent.zsh can run
#   the server and the agent on one Mac. Runs on Linux and needs Go, Node, and
#   yarn.
#
set -euo pipefail
version="${FLEET_VERSION:-v5.0.1}"
out="$(realpath "$1")"
src=$(mktemp -d)

git clone -q --depth 1 --branch "fleet-$version" https://github.com/fleetdm/fleet "$src"
cd "$src"
echo "Building the web interface"
yarn install --frozen-lockfile --silent 2>&1 | tail -3
NODE_ENV=production NODE_OPTIONS=--max-old-space-size=6144 make generate-js 2>&1 | tail -5
make generate-go 2>&1 | tail -3
echo "Building the server"
module=$(awk '/^module /{print $2}' go.mod)
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -tags full,fts5,netgo -trimpath \
  -ldflags "-s -w -X $module/server/version.appName=fleet -X $module/server/version.version=${version#v}" \
  -o "$out" ./cmd/fleet
ls -lh "$out"
