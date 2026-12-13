# Every check runs the same way as in CI (.github/workflows/ci.yml). Tools run in Docker where possible.
IMAGE      ?= devops-challenge-2025:local
PY         := python:3.12-slim
TRIVY      := aquasec/trivy:0.66.0
KUBECONFORM := ghcr.io/yannh/kubeconform:v0.7.0
TFLINT     := ghcr.io/terraform-linters/tflint:v0.59.1
PROM       := prom/prometheus:v3.5.0

.PHONY: help check test lint image smoke scan k8s-validate tf-validate alerts-test rolling-test up down

help: ## Show targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

check: lint test image smoke scan k8s-validate tf-validate alerts-test ## Run every check except the kind rolling-update test

test: ## Unit tests with coverage (in a Python container)
	docker run --rm -v "$(CURDIR)/app":/app -w /app $(PY) sh -c \
	  'pip install -q -r requirements-dev.txt && pytest --cov=main --cov-report=term-missing --cov-fail-under=95'

lint: ## ruff, hadolint, shellcheck and actionlint
	docker run --rm -v "$(CURDIR)/app":/app -w /app $(PY) sh -c 'pip install -q -r requirements-dev.txt && ruff check . && ruff format --check .'
	docker run --rm -i hadolint/hadolint:v2.14.0 < Dockerfile
	docker run --rm -v "$(CURDIR)":/mnt koalaman/shellcheck:v0.10.0 scripts/*.sh
	docker run --rm -v "$(CURDIR)":/repo -w /repo rhysd/actionlint:1.7.7

image: ## Build the image
	docker build -t $(IMAGE) --build-arg API_VERSION=0.0.0-local .

smoke: ## Run the image read-only as non-root and call the endpoints
	@docker rm -f dc-smoke >/dev/null 2>&1 || true
	docker run -d --name dc-smoke --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges:true \
	  -e WEATHER_API_KEY=dummy -p 127.0.0.1:18000:8000 $(IMAGE) >/dev/null
	@for _ in $$(seq 1 30); do curl -fsS http://127.0.0.1:18000/healthz >/dev/null 2>&1 && break; sleep 1; done
	curl -fsS http://127.0.0.1:18000/api/hello; echo
	curl -s -o /dev/null -w "health (dummy key) -> %{http_code}\n" http://127.0.0.1:18000/api/health
	docker exec dc-smoke id
	docker rm -f dc-smoke >/dev/null

scan: ## Trivy: image vulnerabilities and IaC misconfigurations
	docker run --rm -v /var/run/docker.sock:/var/run/docker.sock $(TRIVY) image --scanners vuln \
	  --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 $(IMAGE)
	docker run --rm -v "$(CURDIR)":/src $(TRIVY) config --exit-code 1 --severity CRITICAL,HIGH \
	  --ignorefile /src/.trivyignore /src/k8s
	docker run --rm -v "$(CURDIR)":/src $(TRIVY) config --exit-code 1 --severity CRITICAL,HIGH \
	  --skip-dirs "**/.terraform" --ignorefile /src/.trivyignore /src/terraform

k8s-validate: ## Render the production overlay and validate it against Kubernetes 1.32 schemas
	kubectl kustomize k8s/overlays/eks > /tmp/dc-rendered.yaml
	docker run --rm -v /tmp:/w $(KUBECONFORM) -strict -summary -kubernetes-version 1.32.0 /w/dc-rendered.yaml

tf-validate: ## Terraform fmt, validate for every stack, and tflint (needs terraform on PATH)
	terraform -chdir=terraform fmt -check -recursive
	for d in terraform/bootstrap terraform/environments; do \
	  (cd $$d && terraform init -backend=false -input=false >/dev/null && terraform validate); done
	docker run --rm -v "$(CURDIR)/terraform":/data -w /data $(TFLINT) --init >/dev/null
	docker run --rm -v "$(CURDIR)/terraform":/data -w /data $(TFLINT) --recursive

alerts-test: ## Prometheus rules: syntax check and unit tests
	docker run --rm -v "$(CURDIR)/observability/prometheus":/cfg --entrypoint promtool $(PROM) check rules /cfg/rules.yml
	docker run --rm -v "$(CURDIR)/observability/prometheus":/cfg --entrypoint promtool $(PROM) test rules /cfg/rules_test.yml

rolling-test: ## Zero-downtime rolling update on a throw-away kind cluster (needs kind, kubectl)
	./scripts/k8s-rolling-update-test.sh

up: ## Run the app locally with docker compose on http://127.0.0.1:8000
	docker compose up --build

down: ## Stop docker compose
	docker compose down
