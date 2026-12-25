#!/usr/bin/env bash
# Offline tests: render every Composition and validate the result against the real CRD schemas.
# Needs the crossplane CLI and a Docker daemon (render runs the functions in containers).
# Never contacts a cluster or a cloud. The first run downloads images and provider packages.
#
#   hack/test.sh            run all tests
#   hack/test.sh --update   also rewrite the expected*.txt files from the current renders
#
# Per scenario directory tests/<module>/<scenario>/:
#   xr.yaml                 rendered alone, and once more with each observed*.yaml
#   required.yaml           optional, resources the functions ask for
#   expected.txt            optional, composed "Kind composition-resource-name" lines of the run
#                           without observed state
#   expected-<stem>.txt     the same for the run with <stem>.yaml
#
# Keep this bash 3.2 compatible (macOS).
set -euo pipefail

update=0
case "${1:-}" in
  "") ;;
  --update) update=1 ;;
  *) echo "usage: $0 [--update]" >&2; exit 2 ;;
esac

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

crossplane_version=v2.5.0
crossplane_image=xpkg.crossplane.io/crossplane/crossplane:$crossplane_version

command -v crossplane >/dev/null 2>&1 || { echo "error: crossplane CLI not found on PATH" >&2; exit 1; }

# Rancher Desktop does not create /var/run/docker.sock unless admin access is enabled.
if [ -z "${DOCKER_HOST:-}" ] && [ "$(uname -s)" = Darwin ] &&
  [ ! -S /var/run/docker.sock ] && [ -S "$HOME/.rd/docker.sock" ]; then
  export DOCKER_HOST="unix://$HOME/.rd/docker.sock"
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/abstractions-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
schemas=$tmp/schemas
mkdir "$schemas"

passed=0
failed=0

ok() {
  passed=$((passed + 1))
  echo "ok   $1"
}

fail() { # message [log file]
  failed=$((failed + 1))
  echo "FAIL $1" >&2
  if [ -n "${2:-}" ] && [ -f "$2" ]; then sed 's/^/     /' "$2" >&2; fi
}

validate() { # resources (file, directory, comma separated list or -)
  crossplane resource validate "$schemas" "$1" \
    --error-on-missing-schemas --crossplane-image="$crossplane_image"
}

# ── Version pins ────────────────────────────────────────────────────────────
installed_packages() {
  sed -n 's/^ *package: *//p' install/providers/providers.yaml install/functions.yaml | sort
}
declared_packages() {
  awk '$1 == "package:" { p = $2 } $1 == "version:" && p != "" { print p ":" $2; p = "" }' crossplane.yaml | sort
}
installed_packages >"$tmp/installed"
declared_packages >"$tmp/declared"
if diff "$tmp/installed" "$tmp/declared" >"$tmp/pins.diff"; then
  ok "package pins: crossplane.yaml matches install/"
else
  fail "package pins: install/ (<) and crossplane.yaml (>) differ" "$tmp/pins.diff"
fi

# ── Schemas: one Provider manifest per installed package, plus all XRDs ─────
sed -n 's/^ *package: *//p' install/providers/providers.yaml | while read -r package; do
  name=${package##*/}
  cat <<EOF
---
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: crossplane-contrib-${name%%:*}
spec:
  package: $package
EOF
done >"$schemas/providers.yaml"

# External Secrets CRDs, for the ExternalSecret manifests under install/.
eso_version=v3.0.0
eso_sha256=006bc6feedb21c95b75e83f5548f9977d4db7f9537a50945c2d9ac429944697b
eso_crds=${XDG_CACHE_HOME:-$HOME/.cache}/platform-apis/external-secrets-$eso_version.yaml
if [ ! -f "$eso_crds" ]; then
  mkdir -p "$(dirname "$eso_crds")"
  curl -fsSL -o "$tmp/eso.yaml" \
    "https://raw.githubusercontent.com/external-secrets/external-secrets/$eso_version/deploy/crds/bundle.yaml"
  mv "$tmp/eso.yaml" "$eso_crds"
fi
echo "$eso_sha256  $eso_crds" | shasum -a 256 -c - >/dev/null ||
  { echo "error: $eso_crds does not match the pinned checksum; delete it and rerun" >&2; exit 1; }
cp "$eso_crds" "$schemas/external-secrets.yaml"

for xrd in apis/*/definition.yaml; do
  module=$(basename "$(dirname "$xrd")")
  cp "$xrd" "$schemas/xrd-$module.yaml"
  [ -f "apis/$module/composition.yaml" ] || fail "$module: has a definition.yaml but no composition.yaml"
done

# ── Render and validate ─────────────────────────────────────────────────────
# Managed resource kinds seen in any render, to check against the activation policy.
: >"$tmp/kinds"

collect_kinds() {
  awk '
    /^---/ { api = "" }
    /^apiVersion: / { api = $2 }
    /^kind: / && api ~ /\.m\.(upbound\.io|crossplane\.io)\// && $2 !~ /ProviderConfig/ {
      split(api, a, "/")
      k = tolower($2)
      if (k ~ /[^aeiou]y$/) k = substr(k, 1, length(k) - 1) "ies"
      else if (k ~ /s$/) k = k "es"
      else k = k "s"
      print k "." a[1]
    }' "$1" >>"$tmp/kinds"
}

composed_resources() { # render output -> sorted "Kind composition-resource-name" lines
  awk '
    function flush() { if (name != "") print kind " " name; kind = ""; name = ""; meta = 0 }
    /^---/ { flush(); next }
    /^kind: / { kind = $2 }
    /^[^ ]/ { meta = ($1 == "metadata:") }
    meta && /^    crossplane\.io\/composition-resource-name: / { name = $2; gsub(/"/, "", name) }
    END { flush() }' "$1" | LC_ALL=C sort
}

# Compares the composed resources with the expected file, if there is one.
check_expected() { # label expected-file
  composed_resources "$tmp/render.yaml" >"$tmp/composed"
  if [ "$update" -eq 1 ]; then
    cp "$tmp/composed" "$2"
    ok "$1 (wrote $2)"
  elif [ -f "$2" ] && ! diff "$2" "$tmp/composed" >"$tmp/log"; then
    fail "$1: composed resources differ from $2 (< expected, > rendered)" "$tmp/log"
  else
    ok "$1"
  fi
}

render_case() { # label module scenario-dir [observed file]
  label=$1
  module=$2
  dir=$3
  observed=${4:-}
  expected=${dir}expected.txt
  if [ -n "$observed" ]; then
    stem=$(basename "$observed" .yaml)
    expected=${dir}expected-$stem.txt
  fi
  set -- composition render "${dir}xr.yaml" "apis/$module/composition.yaml" install/functions.yaml \
    --xrd "apis/$module/definition.yaml" --crossplane-version="$crossplane_version" -x --timeout=5m
  if [ -n "$observed" ]; then set -- "$@" -o "$observed"; fi
  if [ -f "${dir}required.yaml" ]; then set -- "$@" --required-resources "${dir}required.yaml"; fi

  if ! crossplane "$@" >"$tmp/render.yaml" 2>"$tmp/log"; then
    fail "$label: render failed" "$tmp/log"
    return 0
  fi
  if [ "$(grep -c '^apiVersion:' "$tmp/render.yaml")" -lt 2 ]; then
    fail "$label: render composed no resources" "$tmp/render.yaml"
    return 0
  fi
  if grep -n '<no value>' "$tmp/render.yaml" >"$tmp/log"; then
    fail "$label: a template rendered a missing value" "$tmp/log"
    return 0
  fi
  # Crossplane may only create IAM roles that carry the permissions boundary (cloud-bootstrap).
  if ! awk '
    function flush() { if (role && !boundary) bad = 1; role = 0; boundary = 0 }
    /^---/ { flush(); api = ""; next }
    /^apiVersion: / { api = $2 }
    /^kind: Role$/ && api ~ /^iam\.aws/ { role = 1 }
    /^    permissionsBoundary: arn:/ { boundary = 1 }
    END { flush(); exit bad }' "$tmp/render.yaml"; then
    fail "$label: an IAM Role has no permissionsBoundary" "$tmp/render.yaml"
    return 0
  fi
  collect_kinds "$tmp/render.yaml"
  if validate - <"$tmp/render.yaml" >"$tmp/log" 2>&1; then
    check_expected "$label" "$expected"
  else
    fail "$label: validation failed" "$tmp/log"
  fi
}

shopt -s nullglob
modules=0
for composition in apis/*/composition.yaml; do
  module=$(basename "$(dirname "$composition")")
  modules=$((modules + 1))
  cases=0
  for dir in tests/"$module"/*/; do
    [ "$(basename "$dir")" = invalid ] && continue
    [ -f "${dir}xr.yaml" ] || { fail "${dir}: no xr.yaml"; continue; }
    cases=$((cases + 1))
    render_case "${dir}xr.yaml" "$module" "$dir"
    for observed in "$dir"observed*.yaml; do
      render_case "${dir}xr.yaml + $(basename "$observed")" "$module" "$dir" "$observed"
    done
    # An expected file whose observed file is gone would never be checked.
    for expected in "$dir"expected-*.txt; do
      stem=$(basename "$expected" .txt)
      stem=${stem#expected-}
      [ -f "$dir$stem.yaml" ] || fail "$expected: there is no $dir$stem.yaml"
    done
  done
  [ "$cases" -gt 0 ] || fail "$module: no tests in tests/$module/*/xr.yaml"
done
[ "$modules" -gt 0 ] || fail "no apis/*/composition.yaml found"

# ── Inputs that must be rejected ────────────────────────────────────────────
# A non-zero exit is not enough: a typo in the kind would also give one. Require a real failure.
for file in tests/*/invalid/*.yaml; do
  if validate "$file" >"$tmp/log" 2>&1; then
    fail "$file: accepted, but must be rejected" "$tmp/log"
  elif grep -Eq ' 0 missing schemas, .* [1-9][0-9]* failure cases' "$tmp/log"; then
    ok "$file rejected"
  else
    fail "$file: validate did not reach a verdict" "$tmp/log"
  fi
done

# ── Examples and install manifests ──────────────────────────────────────────
# Flux objects and the admission policy have no schema here and are not checked.
examples=$(find examples -name '*.yaml' 2>/dev/null | LC_ALL=C sort)
for file in $examples install/functions.yaml install/providers/*.yaml \
  install/config/aws.yaml install/config/cloudflare.yaml \
  install/config/namespace.yaml install/config/secrets.yaml; do
  if validate "$file" >"$tmp/log" 2>&1; then
    ok "$file"
  else
    fail "$file: validation failed" "$tmp/log"
  fi
done

# ── Every composed managed resource kind must be activated ──────────────────
sed -n 's/^ *- *\([a-z0-9]*\.[a-z0-9.-]*\) *$/\1/p' install/providers/activation-policy.yaml |
  sort -u >"$tmp/activated"
sort -u "$tmp/kinds" | comm -23 - "$tmp/activated" >"$tmp/inactive"
if [ -s "$tmp/inactive" ]; then
  fail "kinds composed but missing from install/providers/activation-policy.yaml" "$tmp/inactive"
else
  ok "activation policy covers every composed managed resource"
fi

echo
echo "modules: $modules  passed: $passed  failed: $failed"
[ "$failed" -eq 0 ]
