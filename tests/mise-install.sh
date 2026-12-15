#!/usr/bin/env bash
# Test the public GitHub backend, not a local plugin or a rebuilt package.
set -euo pipefail

repo=flyflippy-prog/dotcheck
tool="github:$repo"
checkout="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="$checkout/tests/fixtures/failed.trx"
tag="${1:-}"

[[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] || {
  echo 'This check requires Linux x64' >&2; exit 1;
}
command -v mise >/dev/null
command -v gh >/dev/null
command -v jq >/dev/null
[[ -f "$fixture" ]]
if [[ -z "$tag" ]]; then
  tag="$(gh api "repos/$repo/releases/latest" --jq .tag_name)"
fi
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo 'Expected a stable vMAJOR.MINOR.PATCH tag' >&2; exit 1;
}
version="${tag#v}"
# Linux packages first shipped in 1.3.0.
baseline=1.3.0
if [[ "$(printf '%s\n%s\n' "$baseline" "$version" | sort -V | head -n1)" != "$baseline" ]]; then
  echo 'No supported Linux archive for this version' >&2; exit 1;
fi

# Check the actual release and immutable asset identity before testing.
release="$(gh api "repos/$repo/releases/tags/$tag")"
asset="dotcheck-$version-linux-x64.tar.gz"
jq -e --arg tag "$tag" --arg asset "$asset" \
  '.tag_name == $tag and (.draft | not) and (.prerelease | not) and
   (.published_at != null) and
   ([.assets[] | select(.name == $asset and .state == "uploaded" and
      (.digest | test("^sha256:[a-fA-F0-9]{64}$")))] | length == 1)' \
  <<< "$release" >/dev/null
commit="$(gh api "repos/$repo/commits/$tag" --jq .sha)"
[[ "$commit" =~ ^[a-f0-9]{40}$ ]]
# Reuse the read-only CI token for Mise API requests. Keep it in a
# non-exported shell variable and never pass it to mise exec or dotcheck.
latest="$(gh api "repos/$repo/releases/latest" --jq .tag_name)"
unset mise_api_token
mise_api_token="${MISE_GITHUB_TOKEN:-${GITHUB_TOKEN:-${GH_TOKEN:-}}}"
unset GH_TOKEN GITHUB_TOKEN MISE_GITHUB_TOKEN
mise_use() {
  MISE_GITHUB_TOKEN="$mise_api_token" mise use "$@"
}

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home"
export XDG_CONFIG_HOME="$work/config"
export XDG_DATA_HOME="$work/data"
export XDG_CACHE_HOME="$work/cache"
export XDG_STATE_HOME="$work/state"
export MISE_CONFIG_DIR="$XDG_CONFIG_HOME/mise"
export MISE_DATA_DIR="$XDG_DATA_HOME/mise"
export MISE_CACHE_DIR="$XDG_CACHE_HOME/mise"
export MISE_STATE_DIR="$XDG_STATE_HOME/mise"
export MISE_YES=1
# Query GitHub directly rather than rely on the public versions cache.
export MISE_USE_VERSIONS_HOST=false
mkdir -p "$HOME" "$work/project"
cd "$work/project"

verify_install() {
  local expected="$1" expected_commit="${2:-}" root resolved package identity output code
  root="$(mise where "$tool@$expected")"
  resolved="$(mise which dotcheck)"
  [[ -f "$resolved" && -x "$resolved" ]]
  root="$(realpath "$root")"
  resolved="$(realpath "$resolved")"
  [[ "$root" == "$MISE_DATA_DIR/"* && "$resolved" == "$root/"* && "${resolved##*/}" == dotcheck ]]
  package="$(dirname "$resolved")"
  for name in LICENSE NOTICE DOTNET-LICENSE.TXT DOTNET-THIRD-PARTY-NOTICES.TXT build-metadata.json SHA256SUMS.txt; do
    [[ -s "$package/$name" ]]
  done
  (cd "$package" && sha256sum --strict -c SHA256SUMS.txt)
  # Assert the execution environment does not inherit the API token.
  mise exec -- sh -c 'test -z "${MISE_GITHUB_TOKEN:-}${GITHUB_TOKEN:-}${GH_TOKEN:-}"'
  identity="$(mise exec -- dotcheck --version -Json)"
  jq -e --arg version "$expected" --arg commit "$expected_commit" \
    '.toolVersion == $version and .runtimeId == "linux-x64" and
     .buildMode == "managed" and ($commit == "" or .buildId == $commit)' <<< "$identity" >/dev/null
  jq -e --arg version "$expected" --arg commit "$expected_commit" \
    '.version == $version and .target == "linux-x64" and .selfContained == true and
     .localEvidenceIncluded == false and ($commit == "" or .gitHead == $commit)' \
    "$package/build-metadata.json" >/dev/null

  # Expected nonzero exit: this fixture describes one failed test.
  code=0
  output="$(mise exec -- dotcheck -Path "$fixture" -Mode Failed -Top 1)" || code=$?
  [[ "$code" == 1 ]]
  grep -Fxq 'FAIL matched=1 omitted=0' <<< "$output"
  grep -Fxq 'test=Synthetic.Fail' <<< "$output"
  printf 'PASS Mise command resolution, identity, payload, licenses and saved TRX (%s)\n' "$expected"
}

# Explicit version selection and transition to the release under test.
mise_use -g "$tool@$baseline"
verify_install "$baseline"
mise_use -g "$tool@$version"
verify_install "$version" "$commit"

# Exercise the unversioned/latest installation path when the target is latest.
# A later publication is not a failure of a run for an older release.
if [[ "$latest" == "$tag" ]]; then
  mise_use -g "$tool@latest"
  verify_install "$version" "$commit"
fi

# Remove the configured tool, not merely the downloaded archive.
root="$(mise where "$tool@$version")"
mise unuse -g "$tool"
[[ ! -e "$root" ]]
if mise where "$tool@$version" >/dev/null 2>&1; then
  echo 'Mise retained a removed version' >&2; exit 1
fi
if mise exec -- sh -c 'command -v dotcheck' >/dev/null 2>&1; then
  echo 'dotcheck still resolves after removal' >&2; exit 1
fi
echo 'PASS Mise installation, version change, command execution and removal'
