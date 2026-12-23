CLUSTER      := gitops-argocd
ARGO_VERSION := 10.20.13
APP_REPO     := https://github.com/jongold9/devops-platform.git
# Always target the kind cluster, never whatever context is currently active.
KUBECTL       = kubectl --context kind-$(CLUSTER)
HELM          = helm --kube-context kind-$(CLUSTER)

.PHONY: up argocd status ui bump-dev promote test e2e down

up: argocd ## Argo CD in kind, following this repository on GitHub
	$(KUBECTL) apply -f bootstrap/root.yaml

argocd:
	kind get clusters | grep -qx $(CLUSTER) || kind create cluster --name $(CLUSTER) --wait 2m
	$(HELM) upgrade --install argocd argo-cd \
		--repo https://argoproj.github.io/argo-helm --version $(ARGO_VERSION) \
		--namespace argocd --create-namespace -f bootstrap/argocd-values.yaml --wait --timeout 10m

status:
	$(KUBECTL) -n argocd get applications

ui:
	@echo "https://localhost:8080  user: admin  password: $$($(KUBECTL) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
	$(KUBECTL) -n argocd port-forward svc/argocd-server 8080:443

bump-dev: ## Point dev at the latest devops-platform commit
	sha=$$(git ls-remote $(APP_REPO) refs/heads/main | cut -f1) && test -n "$$sha" && \
		echo "version: \"$$sha\"" > envs/dev/version.yaml
	git diff -- envs

promote: ## Give prod exactly what dev runs
	cp envs/dev/version.yaml envs/prod/version.yaml
	git diff -- envs

test:
	./validate.sh

# Always a fresh cluster, so results of an earlier run cannot pass the test. Kept on failure.
e2e: CLUSTER := gitops-argocd-e2e
e2e:
	kind delete cluster --name $(CLUSTER)
	$(MAKE) argocd CLUSTER=$(CLUSTER)
	KUBECTL="$(KUBECTL)" ./e2e.sh
	kind delete cluster --name $(CLUSTER)

down:
	kind delete cluster --name $(CLUSTER)
