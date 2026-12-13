# Part B: scaling an e-commerce application

Diagram source: [`architecture.mmd`](architecture.mmd). Rendered image: [`architecture.png`](architecture.png).
The diagram renders on GitHub from the `.mmd` file.

The brief gives no load numbers, so the figures below are stated assumptions, not measurements.

## Requirements mapping

| Requirement from the brief | Where it is handled |
|---|---|
| Different read and write APIs | Separate **read** and **write** deployments behind the same ALB (path or header routing). Reads use caches and replicas. Writes use the primary database and queues |
| Background job processing for large data | SQS queues with worker deployments (KEDA scales them on queue depth). Bulk imports and exports run as jobs, not in the request |
| Reliance on external systems for product lists | An **ingestion adapter** pulls or receives the partner feed into our own catalog store. Reads never call the partner synchronously. Timeouts, retries and a circuit breaker protect the adapter |
| Global traffic with variable peaks | CloudFront and Route 53 latency routing at the edge. Autoscaling on requests and queue depth, plus scheduled pre-scaling for sales events |
| Scalable and cost-effective | Cache first, queue for slow work, Spot and Graviton for workers, scale to zero for batch-only components |
| Millions of requests | Capacity arithmetic below. Most read traffic is served from the CDN and Redis, not from the origin |

## Capacity arithmetic (assumptions)

| Input | Value |
|---|---|
| Requests per day | 10 million (about 1 in 3 is a product-list or product-detail read) |
| Average load | 10,000,000 / 86,400 ≈ **116 requests/s** |
| Peak factor (sales event, global) | 10× average ≈ **1,160 requests/s** |
| Share of reads cacheable at CDN (60 s TTL, public catalog) | 80% |
| Origin load at peak | 1,160 × (1 − 0.8) ≈ **230 requests/s** for the whole origin, of which reads are a fraction |
| Each origin pod | Assume 300 requests/s per pod after load testing. Peak needs about 1 pod, so **plan for 6 to 10 pods** with headroom for three AZs |
| Writes at peak | Assume 15% of peak ≈ 175 writes/s. Aurora Writer handles this with room to spare. Writes that are not user-facing go to SQS |

These are the numbers to replace with load-test results. The design scales linearly on the read side because reads are cached, and on the write side because slow work is queued.

## Read path

1. Route 53 (latency-based) sends the user to the nearest edge.
2. CloudFront serves cached catalog and product-list responses (`Cache-Control: public, max-age=60, stale-while-revalidate=300`). Static assets and images come from S3 through CloudFront with long TTLs and versioned names.
3. On a miss, the request reaches the ALB, then a **read API** pod.
4. The read API checks Redis. On a miss it reads DynamoDB (catalog, single-digit millisecond reads, auto scaling) or OpenSearch for search.
5. It never calls the partner feed directly.

## Write path

1. Cart and session writes go to Redis (fast, expiring) with periodic write-behind to Aurora.
2. Checkout is synchronous for the user: validate stock, reserve, then call the payment provider with a timeout and a circuit breaker. The API returns the order state.
3. Non-blocking follow-up work (email, fulfilment, invoice) is published to SQS with the order ID. Workers consume it.
4. All write endpoints accept an `Idempotency-Key` header, stored in Redis, so client retries do not duplicate orders.

## Background jobs and large data

- **Bulk product import:** the seller uploads a file to S3 with a presigned URL. The S3 event goes to SQS. Workers read the file in chunks, validate, and write to DynamoDB and Aurora in batches. Failed chunks go to a dead-letter queue, with an alert.
- **Exports and reports:** requested through the API as a job, written to S3, and announced with a signed download link.
- **Concurrency control:** a per-tenant limit (SQS message group or KEDA `maxReplicaCount`) stops one large import from starving others.

## External product feed

- The partner system is the source of truth. Our adapter receives webhooks or pulls on a schedule, and writes to our catalog store.
- If the partner is slow or down, the catalog keeps serving the last good data. The staleness is visible in a metric and on the product page if needed.
- Adapter calls use timeouts, retries with backoff and jitter, and a circuit breaker. Feed errors are queued and retried, never returned to shoppers.

## Global traffic and variable peaks

- **Edge:** CloudFront and Route 53 keep the first hop close to the user. WAF rate limits protect the origin from bot spikes.
- **Phase 1 (this design):** one primary region in Singapore (`ap-southeast-1`), three AZs. Reads are cached globally through CloudFront.
- **Phase 2 (when traffic justifies it):** read replicas of the catalog (DynamoDB global tables) in a second region, with latency-based routing for reads. Writes stay in the primary region because Aurora Global Database replicates reads only.
- **Peaks:** autoscaling (HPA on CPU and requests per second, Karpenter for nodes) handles gradual load. For known events, a schedule raises the minimum replica count before the event. SQS absorbs the write spikes.

## Cost levers

- CDN and Redis absorb most reads, so the database and pods are sized for the remaining 20%.
- Graviton (arm64) for API and workers, about 20% lower cost per unit of work for typical web workloads.
- Spot for workers that can retry (imports, exports, emails). On-demand only for the API baseline.
- Scale-to-zero for batch-only components (KEDA).
- Savings Plans for the steady baseline, after one or two months of real usage.
- Aurora Serverless v2 or a smaller writer for staging.

## Reliability and failure modes

| Failure | What happens |
|---|---|
| Partner feed down | Catalog serves last good data. Alert after N minutes. Adapter retries |
| Payment provider slow | Circuit opens. Checkout returns a clear retryable error. No duplicate charge because of idempotency keys |
| Worker crash mid-job | SQS visibility timeout returns the message. Jobs are idempotent per chunk |
| AZ failure | Pods and nodes spread across three AZs. Aurora Multi-AZ failover within about a minute |
| Region failure (phase 1) | Not automatic. The runbook restores in another region from backups or after Phase 2 is live |
| Cache node failure | Redis replica promotes. Reads fall back to DynamoDB, slower but correct |

## Security

- Private subnets for all data stores. VPC endpoints for S3, SQS and DynamoDB keep that traffic off the internet.
- Pod Identity (or IRSA) for per-service AWS permissions, no static keys.
- KMS encryption for Aurora, S3, SQS and Secrets Manager. Secrets come from Secrets Manager, not from git.
- WAF managed rules, rate limits, and a separate admin API behind SSO and a restricted allow-list.

## Observability

- OpenTelemetry in every service. Metrics to Prometheus and Grafana (or Amazon Managed Prometheus), traces to AWS X-Ray or Jaeger, logs to CloudWatch Logs.
- SLOs: availability 99.9% for reads and checkout, p95 latency under 300 ms for cached reads, queue age under 5 minutes for order follow-up.
- Alerts on SLO burn rate, queue age, DLQ depth, and feed staleness.

## Trade-offs I chose

- **Aurora PostgreSQL for orders** over DynamoDB: orders need transactions and joins for reporting. Reads scale with replicas and cache.
- **DynamoDB for the catalog**: a high-volume, key-based read pattern that scales without management.
- **Queues over synchronous calls** for anything that can wait. The user sees a `202 Accepted` and a status endpoint.
- **One region first**: multi-region writes cost much more in complexity and money than the brief's scale requires. The read side is designed to go multi-region later.

## What is not built

This is a design, not a deployment. Nothing in this part has been load-tested. The capacity figures are assumptions. The diagram shows the target architecture, not the implementation in this repo, which only covers Part A.
