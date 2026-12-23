#!/usr/bin/env bash
# Runs the real GitOps loop in kind: deploy, self-heal, change through git, roll back with git revert.
# Argo CD reads this working tree from a git server inside the cluster, so nothing has to be pushed first.
set -euo pipefail
cd "$(dirname "$0")"
KUBECTL=${KUBECTL:-kubectl --context kind-gitops-argocd-e2e}
UPSTREAM=https://github.com/jongold9/gitops-argocd.git
IN_CLUSTER=git://git.git-server.svc/gitops.git
PORT=${PORT:-19418}

tmp=$(mktemp -d)
forward=
cleanup() {
  [ -z "$forward" ] || kill "$forward" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

retry() {
  for _ in $(seq 60); do
    if "$@" >/dev/null 2>&1; then echo "ok: $*"; return 0; fi
    sleep 5
  done
  echo "FAIL: $*" >&2
  $KUBECTL -n argocd get applications >&2 || true
  return 1
}

version_of()  { grep -oE '[0-9a-f]{40}' "envs/$1/version.yaml"; }
replicas_of() { sed -n 's/^replicas: //p' "envs/$1/values.yaml"; }
app_field()  { $KUBECTL -n argocd get application "$1" -o jsonpath="$2"; }

# No grep -q on kubectl output: it exits early and pipefail would report SIGPIPE as a failure.
healthy() { [ "$(app_field "$1" '{.status.sync.status}/{.status.health.status}')" = Synced/Healthy ]; }
serves()  { $KUBECTL get --raw "/api/v1/namespaces/demo-$1/services/demo-app:80/proxy/" | grep "$2"; }
ready()   { [ "$($KUBECTL -n "demo-$1" get deploy demo-app -o jsonpath='{.status.readyReplicas}/{.spec.replicas}')" = "$2/$2" ]; }
rejected() { app_field "$1" '{.status.conditions[?(@.type=="InvalidSpecError")].message}' | grep "namespace 'kube-system' do not match"; }

push() {
  git -C "$tmp/repo" push --quiet "git://127.0.0.1:$PORT/gitops.git" main
  # Refresh now instead of waiting for the polling interval.
  $KUBECTL -n argocd annotate application --all argocd.argoproj.io/refresh=normal --overwrite >/dev/null
}

$KUBECTL apply -f e2e-git-server.yaml
$KUBECTL -n git-server rollout status deploy/git --timeout 3m
$KUBECTL -n git-server port-forward svc/git "$PORT:9418" >/dev/null &
forward=$!
retry git ls-remote "git://127.0.0.1:$PORT/gitops.git"

mkdir "$tmp/repo"
cp -R apps bootstrap envs "$tmp/repo/"
grep -rl "$UPSTREAM" "$tmp/repo" | while read -r file; do
  sed "s|$UPSTREAM|$IN_CLUSTER|" "$file" > "$tmp/file" && cp "$tmp/file" "$file"
done
git -C "$tmp/repo" init --quiet --initial-branch main
git -C "$tmp/repo" config user.name e2e
git -C "$tmp/repo" config user.email e2e@example.com
git -C "$tmp/repo" add .
git -C "$tmp/repo" commit --quiet -m "Working tree under test"
git -C "$tmp/repo" push --quiet --force "git://127.0.0.1:$PORT/gitops.git" main

dev=$(replicas_of dev)
prod=$(replicas_of prod)

echo "== deploy"
$KUBECTL apply -f "$tmp/repo/bootstrap/root.yaml"
for app in root demo-dev demo-prod; do retry healthy "$app"; done
for env in dev prod; do retry serves "$env" "$(version_of "$env")"; done
retry ready dev "$dev"
retry ready prod "$prod"

echo "== self-heal: manual changes are reverted"
$KUBECTL -n demo-prod scale deploy/demo-app --replicas $((prod + 1))
retry ready prod "$prod"
$KUBECTL -n demo-prod delete service demo-app
retry serves prod "$(version_of prod)"

echo "== change through git"
sed "s/^replicas: .*/replicas: $((prod + 1))/" envs/prod/values.yaml > "$tmp/repo/envs/prod/values.yaml"
git -C "$tmp/repo" commit --quiet -am "Scale prod up"
push
retry ready prod $((prod + 1))

echo "== roll back with git revert"
git -C "$tmp/repo" revert --no-edit HEAD >/dev/null
push
retry ready prod "$prod"
retry healthy demo-prod

echo "== the project blocks other namespaces"
$KUBECTL apply -f - <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: outside-project
  namespace: argocd
spec:
  project: demo
  source:
    repoURL: https://github.com/jongold9/devops-platform.git
    targetRevision: $(version_of prod)
    path: helm/demo-app
  destination:
    server: https://kubernetes.default.svc
    namespace: kube-system
YAML
retry rejected outside-project
$KUBECTL -n argocd delete application outside-project
echo "all checks passed"
