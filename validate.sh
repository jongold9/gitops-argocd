#!/usr/bin/env bash
# Static checks: every environment renders with its pinned chart and matches the Kubernetes schemas.
set -euo pipefail
cd "$(dirname "$0")"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git clone --quiet https://github.com/jongold9/devops-platform.git "$tmp/src"

crds='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
kubeconform -strict -summary -schema-location default -schema-location "$crds" bootstrap/root.yaml apps

for env in envs/*/; do
  version=$(sed -n 's/^version: //p' "$env/version.yaml")
  [[ $version =~ ^[0-9a-f]{40}$ ]] || { echo "FAIL: $env needs a full commit SHA" >&2; exit 1; }
  git -C "$tmp/src" checkout --quiet "$version"
  echo "$env $version"
  helm template demo-app "$tmp/src/helm/demo-app" -f "$env/values.yaml" --set-string "image.tag=$version" |
    kubeconform -strict -summary
done
