#!/usr/bin/env bash
# Bring bambu-mcp in this repo to the latest upstream version, in place.
#
# schwarztim/bambu-mcp has no tags or releases: the version is `version` in its
# package.json (what Argus reads too). The pin moves only when that version
# changes, to the main commit that carries it. mcp-proxy follows npm within its
# current major. Called by the upstream-watch workflow
# (visibilityspots/github-workflows) from the repo root; prints the version.
#
#   .github/upstream-bump.sh             latest main commit with a new version
#   .github/upstream-bump.sh <sha>       a given upstream commit (workflow test runs)
#   .github/upstream-bump.sh --current   print the version in the repo, change nothing
set -euo pipefail

upstream=schwarztim/bambu-mcp
gh_api() { curl -fsSL -H 'Accept: application/vnd.github+json' ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} "https://api.github.com/$1"; }
version_at() { curl -fsSL "https://raw.githubusercontent.com/${upstream}/$1/package.json" | jq -r .version; }

cur_ref=$(sed -n 's/^ARG BAMBU_MCP_REF=//p' Dockerfile | head -n 1)
cur_proxy=$(sed -n 's/.*mcp-proxy@\([0-9.]*\).*/\1/p' Dockerfile | head -n 1)
[[ "$cur_ref" =~ ^[0-9a-f]{40}$ ]] && [ -n "$cur_proxy" ] || { echo "cannot read BAMBU_MCP_REF or mcp-proxy@ from Dockerfile" >&2; exit 2; }
cur_version=$(version_at "$cur_ref")
[ "${1:-}" = --current ] && { echo "$cur_version"; exit 0; }

if [ -n "${1:-}" ]; then
  ref=$1
else
  ref=$(gh_api "repos/${upstream}/commits/main" | jq -r .sha)
fi
[[ "$ref" =~ ^[0-9a-f]{40}$ ]] || { echo "unexpected upstream commit: $ref" >&2; exit 2; }
version=$(version_at "$ref")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "unexpected upstream version: $version" >&2; exit 2; }

# a commit without a version change does not move the pin (unless forced)
if [ -n "${1:-}" ] || { [ "$version" != "$cur_version" ] && [ "$(printf '%s\n%s\n' "$cur_version" "$version" | sort -V | tail -n 1)" = "$version" ]; }; then
  sed -i "s/^ARG BAMBU_MCP_REF=.*/ARG BAMBU_MCP_REF=${ref}/" Dockerfile
  grep -qx "ARG BAMBU_MCP_REF=${ref}" Dockerfile || { echo "BAMBU_MCP_REF not bumped" >&2; exit 3; }
else
  version=$cur_version
fi

major=${cur_proxy%%.*}
proxy=$(curl -fsSL https://registry.npmjs.org/mcp-proxy | jq -r '.versions | keys[]' |
  grep -E "^${major}\.[0-9]+\.[0-9]+$" | sort -V | tail -n 1)
if [ -n "$proxy" ] && [ "$proxy" != "$cur_proxy" ] && [ "$(printf '%s\n%s\n' "$cur_proxy" "$proxy" | sort -V | tail -n 1)" = "$proxy" ]; then
  sed -i "s/mcp-proxy@${cur_proxy}/mcp-proxy@${proxy}/" Dockerfile
  grep -q "mcp-proxy@${proxy}" Dockerfile || { echo "mcp-proxy not bumped" >&2; exit 3; }
fi

echo "$version"
