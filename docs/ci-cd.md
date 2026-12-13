# CI/CD

Three workflows in `.github/workflows/`:

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | pull request, push to `main`, and called by `release.yml` | app tests and lint, Docker lint and build, smoke test, image scan, Kubernetes validation, Terraform validation and scans, workflow and shell lint, zero-downtime rolling-update test on kind |
| `release.yml` | a GitHub release is published | runs `ci.yml`, checks the tag is `vX.Y.Z`, builds, checks the release version is what the API reports, pushes to GHCR, signs with Cosign, deploys to EKS |
| `dependabot.yml` | weekly | opens update PRs for Actions, pip, the Dockerfile base image and Terraform providers and modules |

## Release flow

```
release published (v1.4.0)
  -> ci.yml                      same checks as a pull request
  -> validate-tag                tag must match vMAJOR.MINOR.PATCH; version = 1.4.0
  -> build-push
       build (not pushed) with API_VERSION=1.4.0
       run the container, GET /api/hello, assert version == 1.4.0      <- release check
       push ghcr.io/avsk-net/devops-challenge-2025:1.4.0 (+ sha tag), SBOM and provenance
       cosign sign <image>@<digest>
  -> deploy-production           environment "production" (required reviewer), only if AWS_DEPLOY_ENABLED == true
       cosign verify <image>@<digest>
       create weather-api-secret from the environment secret WEATHER_API_KEY
       kubectl apply -k k8s/overlays/eks   (image pinned by digest)
       rollout status; on failure: rollout undo and fail
       GET http://<load balancer>/api/hello, assert version == 1.4.0; on failure: rollout undo and fail
```

## Why the deploy is gated

The AWS path has not run against a real account. The deploy job runs only when the repository variable
`AWS_DEPLOY_ENABLED` is `true`. Before it can run, these must exist:

- repository variables `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION`, `EKS_CLUSTER_NAME` (outputs of `terraform/bootstrap` and `terraform/environments`)
- the `production` environment with a required reviewer and deployment branches limited to `main`
- the environment secret `WEATHER_API_KEY`

## Branch protection

`main` requires pull requests and passing checks: `ci / app`, `ci / docker`, `ci / kubernetes`, `ci / terraform`, `ci / workflows`,
`ci / kind-rolling-update`. Force pushes and branch deletion are blocked. History is linear.

## Commit and PR hygiene

Commits use the repository's noreply author identity. No AI or tool attribution trailers are added to commits or PRs.
