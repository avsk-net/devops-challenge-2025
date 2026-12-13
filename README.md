# DevOps Challenge 2025: weather API, delivery pipeline and architecture

A Python (FastAPI) weather API taken from source to a deployable, observable release, plus a scaling design for an
e-commerce application. It covers the two parts of the challenge brief:

- **Part A:** the REST API, a hardened container, a release pipeline with a version check and a zero-downtime rollout,
  Terraform for an EKS cluster with a remote state backend, Kubernetes manifests, and observability.
- **Part B:** a cloud architecture diagram and the design reasoning. See [`docs/part-b/`](docs/part-b/README.md).

> **Honesty note.** I did not run anything against a real AWS account. Everything AWS-related is written, validated and
> scanned, and the Terraform is checked against the provider schema, but no `terraform apply`, ECR or EKS deployment has
> been run. The table below says which parts ran and which did not.

## Status

| Area | State | Proof |
|---|---|---|
| API (`/api/hello`, `/api/health`, `/healthz`, `/metrics`) | done, 12 tests, 100% line coverage | [`app/tests`](app/tests), [make check output](docs/evidence/make-check.txt) |
| Container image (non-root, read-only, pinned base, Debian security updates) | built and run locally; Trivy clean for CRITICAL/HIGH with fixes | [make check output](docs/evidence/make-check.txt) |
| Lint (ruff, hadolint, shellcheck, actionlint, tflint) | clean | [make check output](docs/evidence/make-check.txt) |
| Kubernetes manifests (`k8s/`) | 8 resources valid for Kubernetes 1.32 (kubeconform); Trivy clean with two documented exceptions | [make check output](docs/evidence/make-check.txt) |
| Zero-downtime rolling update | **passed on GitHub-hosted kind**: 63 requests during a rollout from 1.0.0 to 1.0.1, 0 non-200 responses (CI job `kind-rolling-update`). A local run is blocked by a host limit (see Known limitations) | [evidence](docs/evidence/k8s-rolling-update.txt), [`scripts/k8s-rolling-update-test.sh`](scripts/k8s-rolling-update-test.sh) |
| Terraform (`terraform/`): bootstrap, network, EKS, staging and production roots | fmt and validate clean; tflint clean; Trivy clean with two documented exceptions; **not applied** | [make check output](docs/evidence/make-check.txt) |
| Observability (Prometheus alerts, metrics, JSON logs) | 5 alert rules, promtool unit tests pass | [`observability/prometheus`](observability/prometheus) |
| CI on pull requests and `main` | **green** on `main` and on PRs #9 and #10 (six required checks, branch protection on) | [`docs/ci-cd.md`](docs/ci-cd.md) |
| Release pipeline (tag check, version check, GHCR push, SBOM, Cosign) | **ran for `v1.0.0`**: checks, build, version check, push, Cosign signing all passed. The image pulls anonymously and reports `1.0.0` | [`release.yml`](.github/workflows/release.yml) |
| Deploy to EKS by digest with rollback | written; **skipped by design** (`AWS_DEPLOY_ENABLED` is `false`); needs an AWS account | [`docs/ci-cd.md`](docs/ci-cd.md) |
| Part B architecture diagram and design | done | [`docs/part-b`](docs/part-b/README.md) |

## Part A: layout

| Path | What it is |
|---|---|
| `app/` | FastAPI app, pinned requirements, tests (`pytest`), lint config |
| `Dockerfile` | Multi-stage build, pinned digest, non-root UID 10001, HEALTHCHECK, OCI labels |
| `docker-compose.yaml` | Local run with the same hardening flags as Kubernetes |
| `k8s/base`, `k8s/overlays/eks` | Namespace, Deployment (rolling, zero unavailable), Service, PDB, HPA, NetworkPolicy |
| `terraform/bootstrap` | State bucket (KMS, versioning, TLS-only), GitHub OIDC provider, deploy role |
| `terraform/modules/network`, `terraform/modules/eks` | VPC (community module) and EKS with access entries, KMS secret encryption, IMDSv2 nodes |
| `terraform/environments` | One root for both environments; `staging.tfvars`, `production.tfvars`, backend files |
| `.github/workflows` | `ci.yml` (checks, also reusable), `release.yml` (release to GHCR and EKS), Dependabot |
| `observability/prometheus` | Alert rules and promtool unit tests |
| `scripts/k8s-rolling-update-test.sh` | Proves zero failed requests during a rolling update on kind |
| `docs/` | CI/CD flow, security notes, evidence |

### API

```text
GET /api/hello    {"hostname","datetime" (YYMMDDHHmm, UTC),"version","weather":{"dhaka":{"temperature","temp_unit":"c"}}}
GET /api/health   200 healthy / 503 unhealthy, checks the weather API (cached 30 s); never includes the API key
GET /healthz      liveness and readiness for Kubernetes; does not call the weather API
GET /metrics      Prometheus metrics (route labels are templates, so cardinality stays bounded)
```

The weather API key is read from `WEATHER_API_KEY`. If it is missing or the upstream fails, `/api/hello` returns
`"temperature": "N/A"` so the service stays up.

### Run it locally

```bash
cp .env.example .env          # set WEATHER_API_KEY; .env is git-ignored
make up                       # docker compose, http://127.0.0.1:8000
curl http://127.0.0.1:8000/api/hello
make down
```

If port 8000 is busy: `APP_PORT=8081 make up`.

### Check everything

```bash
make help        # list targets
make check       # lint, tests, image build and smoke test, scans, k8s and Terraform validation, promtool
make rolling-test   # needs kind and kubectl; see Known limitations first
```

Tools run in Docker where possible, so you need Docker, `kubectl`, and Terraform 1.10+ for `tf-validate`.

### Release

Publish a GitHub release with a tag like `v1.4.0`. The pipeline runs the checks, builds the image with that version,
runs it and checks that `/api/hello` reports the same version, pushes `ghcr.io/avsk-net/devops-challenge-2025:1.4.0`
with an SBOM and provenance, signs it with Cosign, and deploys the signed digest to EKS. If the rollout or the
public version check fails, the deploy job rolls back. Details: [`docs/ci-cd.md`](docs/ci-cd.md).

### Zero downtime

`maxUnavailable: 0` with `maxSurge: 1` means no old pod is removed until its replacement is Ready. Readiness uses
`/healthz`, so a weather API outage does not take pods out of rotation. `preStop: sleep 10` lets the load balancer drain
a pod before SIGTERM. A PodDisruptionBudget guards node drains. The kind script checks this by polling the Service
during an update.

### Secrets

- The API key is in a GitHub environment secret, copied into a Kubernetes Secret at deploy time. It is never in git.
- The Kubernetes Secret is encrypted at rest with KMS (EKS envelope encryption).
- Details: [`docs/security.md`](docs/security.md).

## Part B

Design, requirements mapping and capacity arithmetic: [`docs/part-b/README.md`](docs/part-b/README.md).
Diagram: [`docs/part-b/architecture.png`](docs/part-b/architecture.png) (source: [`architecture.mmd`](docs/part-b/architecture.mmd)).

## Known limitations

- **Not run against AWS.** The state bucket, EKS cluster, deploy role, GHCR visibility for the release package and the
  AWS deploy job are all unexercised. The deploy job stays off until `AWS_DEPLOY_ENABLED` is set to `true`.
- **Local kind run blocked by the host (CI passes).** On the machine used to build this, kube-proxy fails with `too many open files`
  because the host's inotify limits are low (`fs.inotify.max_user_instances=128`). The CI runner has higher limits, so the
  `kind-rolling-update` job is the intended proof. Its evidence file is written by the job.
- **Public EKS endpoint.** GitHub-hosted runners have no fixed IP, so the endpoint cannot be limited to a CIDR list.
  Production should use a private endpoint and a self-hosted runner in the VPC. Documented in `.trivyignore` and `docs/security.md`.
- **Unrestricted node egress.** Nodes need to reach GHCR, the weather API and AWS. Pod-level egress is limited by a NetworkPolicy.
- **No tracing.** Metrics and JSON logs are implemented. OpenTelemetry tracing is not.
- **Logs in CloudWatch** are assumed through Container Insights or Fluent Bit. The cluster add-on is not in the Terraform.
- **Add-ons are not in Terraform:** AWS Load Balancer Controller, metrics-server and kube-prometheus-stack are installed by the platform team (see `k8s/README.md`).
- **Weather API key in the query string.** That is the provider's only option. The code never logs or returns the URL.
- **Terraform plan not run.** Validation and linting ran. A plan needs AWS credentials.

## Use of AI tools

I used an AI coding assistant during this work. It helped write code and configuration, and I set the scope, made the design
decisions and reviewed the results. I treated its output as a draft to verify. Each component was run or checked: unit
tests, lint, image and IaC scanners, promtool, kubeconform and Terraform validation. The checks and my own review caught real problems:
a Python logging call that wrote dict text instead of JSON, an unpinned cosign download with a made-up checksum in an early
draft of the release workflow, an EKS module whose argument names did not match the provider version, base-image glibc
CVEs that failed the image scan, and a poller script that hung on DNS and recorded no samples.
The AWS path has not run against a real account, and the README marks each step that is pending.
