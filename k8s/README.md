# Kubernetes manifests

| Path | Purpose |
|---|---|
| `base/` | Namespace (Pod Security `restricted`), ServiceAccount, ConfigMap, Deployment, Service (LoadBalancer), PodDisruptionBudget, HPA, NetworkPolicy |
| `overlays/eks/` | Production overlay. The release workflow sets the image tag |
| `optional/servicemonitor.yaml` | Prometheus Operator scrape config. Apply only if the CRDs exist |

## Zero-downtime rollout

- `maxUnavailable: 0, maxSurge: 1`: old pods are removed only after a new pod passes its readiness probe.
- Readiness uses `/healthz`, which does not call the weather API. A weather API outage must not take the
  service out of rotation, because the API still answers with `"N/A"`.
- `preStop: sleep 10` gives the load balancer time to stop sending traffic to a pod before SIGTERM.
- The PodDisruptionBudget (`maxUnavailable: 1`) protects against node drains removing too many pods.
- `topologySpreadConstraints` spreads pods across availability zones.

## Secrets

The weather API key is **not** in git. The release workflow creates the Secret `weather-api-secret` from
the GitHub `production` environment secret `WEATHER_API_KEY`. For a manual apply:

```bash
kubectl -n weather-api create secret generic weather-api-secret \
  --from-literal=WEATHER_API_KEY="$WEATHER_API_KEY" --dry-run=client -o yaml | kubectl apply -f -
```

In production, prefer the External Secrets Operator or the Secrets Store CSI driver with AWS Secrets Manager.
A Kubernetes Secret is only base64-encoded at rest unless etcd encryption with KMS is enabled. The EKS module
in `terraform/modules/eks` enables envelope encryption of Secrets with a KMS key.

## Add-ons the cluster needs

These are installed by the platform team, not by this repo. Versions are examples to pin in your own process.

- AWS Load Balancer Controller (for the `LoadBalancer` Service as an NLB).
- metrics-server (for the HPA).
- Optional: kube-prometheus-stack (for `optional/servicemonitor.yaml`).

## Render and validate locally

```bash
kubectl kustomize k8s/overlays/eks > /tmp/rendered.yaml
kubeconform -strict -summary -ignore-missing-schemas /tmp/rendered.yaml
```
