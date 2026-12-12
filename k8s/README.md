# Kubernetes Manifests & Deployment Ownership

> **Source of truth:** `dev`, `staging`, and `prod` deployments are managed via the Helm chart at [`helm/swiftdrop/`](../helm/swiftdrop/README.md) and deployed automatically by [`.github/workflows/infra-cd.yml`](../.github/workflows/infra-cd.yml).

## Directory Layout & Purpose

| Path | Ownership | Status | Notes |
| --- | --- | --- | --- |
| `k8s/base/` | Kustomize (shared base) | **Retained** | Required by `k8s/overlays/assessment` and `infra-ci.yml` (`validate-k8s`). |
| `k8s/overlays/assessment/` | Kustomize (local k3d) | **Active** | Used by `scripts/deploy-assessment-k3d.py` and the `assessment-cluster` CI job. |
| `k8s/overlays/{dev,staging,prod}/` | Kustomize (legacy overlays) | **Frozen / Reference** | Kept temporarily for parity diffs; do **not** apply directly to live Helm-managed clusters. |
| `k8s/scripts/` | Cluster helpers | **Active** | Contains `create-secrets.sh`. |
| `k8s/secrets/` | Secret templates | **Active** | `.env.example` files for provisioning external Kubernetes Secrets outside Helm. |

## Rules for Contributors

1. Do **not** run `kubectl apply -k` against `swiftdrop-staging` or `swiftdrop-prod` — use Helm (`helm upgrade --install`) or push a release tag / dispatch `infra-cd.yml`.
2. Keep `k8s/base/` and `k8s/overlays/assessment/` working whenever modifying shared Ports, Probes, or Secret keys, because CI still runs `validate-k8s` and `assessment-cluster`.
3. Provision Secrets via `k8s/scripts/create-secrets.sh` before deploying Helm; `infra-cd.yml` runs a pre-flight check against all Secrets referenced by the target overlay and aborts immediately if any are missing.
