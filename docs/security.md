# Security notes

## Secrets

- The weather API key is never committed. It lives in a GitHub `production` environment secret and is copied
  into a Kubernetes Secret by the release workflow. Locally it lives in `.env`, which is git-ignored.
- The key is passed to the upstream API in the query string (the provider's only option). The code never logs or
  returns the URL or raw exception text, so the key cannot appear in logs or in `/api/health`. A unit test checks this.
- If a key is ever committed, rotate it at the provider first. Removing it from the tree does not remove it from history.

## Container

- Multi-stage build, pinned base image digest, no compiler or package cache in the runtime image.
- Runs as UID 10001, read-only root filesystem, all capabilities dropped, `no-new-privileges`.
- Trivy scans the image in CI and fails on CRITICAL or HIGH vulnerabilities that have a fix.

## Kubernetes

- Pod Security `restricted` on the namespace. Pods set `runAsNonRoot`, a seccomp profile, `readOnlyRootFilesystem`, and drop ALL capabilities.
- The ServiceAccount does not mount a token.
- A NetworkPolicy limits ingress to port 8000 and egress to DNS and HTTPS.
- Secrets are encrypted at rest with a KMS key (EKS envelope encryption).

## Supply chain

- Actions are pinned to major versions and updated by Dependabot. Python dependencies are pinned exactly.
- The release image is signed with Cosign (keyless, GitHub OIDC). The deploy job verifies the signature
  before it applies the manifest, and the manifest uses the image digest, not a mutable tag.
- The release carries an SBOM and build provenance from BuildKit.

## AWS

- No long-lived AWS keys. GitHub Actions assumes a role with OIDC, and the trust policy only allows the `production` environment of this repository.
- The deploy role can only describe the cluster in AWS. In-cluster rights are a namespace-scoped EKS access entry.
- Terraform state is in S3 with KMS encryption, versioning, a TLS-only bucket policy and S3 native locking.
- IMDSv2 is required on worker nodes. Node volumes are encrypted.

## Accepted risks

See `.trivyignore`. The two accepted findings are the public EKS endpoint (GitHub-hosted runners have no fixed IP,
so a CIDR allow-list cannot work for them) and unrestricted node egress (nodes must reach GHCR, the weather API and AWS).

For production, the recommended setup is a private EKS endpoint and a self-hosted runner inside the VPC.
