# gitops-argocd

Argo CD keeps two environments of [devops-platform](https://github.com/jongold9/devops-platform) in line with this repository. Nobody runs `kubectl apply` or `helm upgrade` against them.

```
devops-platform (code, chart) ──► CI ──► image tagged with the commit SHA
                                                     │
envs/dev/version.yaml ───── promote ─────► envs/prod/version.yaml
        │                                            │
        └──────────► Argo CD (this repo) ◄───────────┘
                     │              │
                  demo-dev      demo-prod
```

| Path | What it does |
|---|---|
| `bootstrap/` | Argo CD values and the root application, the only manifest applied by hand |
| `apps/` | `AppProject` with the permissions, `ApplicationSet` that turns each environment into an application |
| `envs/<name>/version.yaml` | The devops-platform commit to run |
| `envs/<name>/values.yaml` | What differs between environments |

## Run locally

Needs Docker, kind, kubectl and Helm.

```bash
make up       # kind cluster with Argo CD following this repository
make status   # both applications should become Synced and Healthy
make ui       # prints the login, then serves https://localhost:8080
make down
```

## Daily work

| Task | How |
|---|---|
| Release to dev | `make bump-dev`, commit |
| Promote to prod | `make promote`, open a pull request |
| Roll back | `git revert` the commit |
| Add an environment | Add `envs/<name>/` with the two files |

## Design decisions

- **One SHA per environment.** It selects both the chart and the image, so they cannot drift apart, and prod gets exactly what ran in dev.
- **Directories, not branches.** All environments are visible on `main`, and a promotion is a one-line diff.
- **Self-heal and prune are on.** Manual changes are reverted. Resources removed from git are removed from the cluster.
- **Deleting an environment directory keeps its workloads.** A mistaken delete should not take prod down; the leftovers are removed by hand.
- **Projects are allow-lists.** The root application can create only Argo CD projects and application sets. Applications can deploy five resource kinds, from two repositories, to `demo-*` namespaces only, and create only those namespaces.

## Tests

- `make test` renders each environment with its pinned chart and validates the result against the Kubernetes and Argo CD schemas. Needs kubeconform.
- `make e2e` runs the whole loop in kind: deploy, revert manual changes, change through git, roll back with `git revert`, reject a forbidden namespace. Argo CD reads the working tree from a git server inside the cluster, so changes are tested before they are pushed.

CI runs both on every pull request.

## Known limits

- Both environments share one cluster. Separate clusters need a `server` value per environment.
- Argo CD polls git, so a change takes up to about three minutes. A webhook would make it immediate.
- Argo CD itself is upgraded with `make argocd`, not through git.
- There are no secrets here. With real ones I would add External Secrets or SOPS.
