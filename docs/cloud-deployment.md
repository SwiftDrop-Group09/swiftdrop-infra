# Cloud Deployment Guide (OCI Always Free / AWS EC2 + K3s + Vercel)

This guide covers provisioning a cloud-independent single-node K3s cluster on Ubuntu Linux (Oracle Cloud Always Free or AWS EC2) for SwiftDrop `staging` and `production` environments, along with Helm v3 deployment and rollback operations.

---

## 1. Compute & Firewall Prerequisites

| Provider | Recommended Free-Tier Instance | OS | Required Inbound Firewall / Security Group Ports |
|---|---|---|---|
| **OCI Always Free** | `VM.Standard.A1.Flex` (ARM64, 2–4 OCPU, 12–24 GB RAM) | Ubuntu 22.04/24.04 | `80/tcp` (Public HTTP), `22/tcp` & `6443/tcp` (Trusted IP only) |
| **AWS EC2 Free Tier** | `t2.micro` / `t3.micro` (AMD64, 1 vCPU, 1 GB RAM + 2 GB swap) | Ubuntu 22.04/24.04 | `80/tcp` (Public HTTP), `22/tcp` & `6443/tcp` (Trusted IP only) |

> [!TIP]
> On 1 GB RAM AWS EC2 instances, add a 2 GB swap file before installing K3s (`sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile`).

---

## 2. Bootstrap K3s + NGINX Ingress

On the Ubuntu VM:

```sh
git clone https://github.com/SwiftDrop-Group09/swiftdrop-infra.git
cd swiftdrop-infra
chmod +x scripts/k3s-bootstrap.sh
sudo TRUSTED_CIDR="<YOUR_IP>/32" ./scripts/k3s-bootstrap.sh
```

This installs K3s with `--disable=traefik`, installs Helm 3, deploys `ingress-nginx` as a `hostNetwork` DaemonSet on port `80` (no cloud load balancer cost), and creates `swiftdrop-staging` and `swiftdrop-prod` namespaces.

---

## 3. Provision External Secrets (Outside Helm)

All credentials stay outside Helm `values*.yaml` and Git. Before deploying `helm/swiftdrop`, provision these Kubernetes Secrets in the target namespace:

- Core app & broker secrets: `identity-secrets`, `delivery-secrets` (includes `MerchantIntegration__ServiceKey`), `merchant-secrets` (includes matching `Merchant__Orders__Delivery__ServiceKey`), `notifications-secrets`, `rabbitmq-secrets`, and `ghcr-pull-secret`.
- Outbox relay & DB migration secrets (required when `outboxRelay.enabled=true` and `migrations.enabled=true`): `delivery-relay-secrets`, `identity-migration-secrets`, `delivery-migration-secrets`, `merchant-migration-secrets`, and `notifications-migration-secrets`.
- Workload/signing secrets (when `services.identity.signingSecret.enabled=true` / `services.notificationWorker.workloadTokensSecret.enabled=true`): `identity-signing` and `notification-workload-tokens`.

1. Create a read-only GitHub Personal Access Token (`read:packages` scope) for pulling images from GHCR.
2. Copy the example env files in `k8s/secrets/*.env.example` to `k8s/secrets/*.env` (ignored by Git), fill in your Neon PostgreSQL connection strings, RabbitMQ passwords, and set the same 64-character hex gRPC key (`openssl rand -hex 32`) in both `Merchant__Orders__Delivery__ServiceKey` (`merchant.env`) and `MerchantIntegration__ServiceKey` (`delivery.env`).
3. Run `create-secrets.sh` for the target namespace:

```sh
export GHCR_USERNAME="<github-username>"
export GHCR_READ_TOKEN="<read-packages-pat>"
./k8s/scripts/create-secrets.sh swiftdrop-staging
# or for production:
./k8s/scripts/create-secrets.sh swiftdrop-prod
```

---

## 4. Helm Deployment & Rollback (`helm/swiftdrop/`)

Validate and inspect rendered manifests locally before deploying:

```sh
helm lint --strict ./helm/swiftdrop -f ./helm/swiftdrop/values-staging.yaml
helm template swiftdrop ./helm/swiftdrop \
  -n swiftdrop-staging \
  -f ./helm/swiftdrop/values-staging.yaml \
  --set-string global.imageTag=sha-58ceb54
```

Deploy or upgrade a release with an immutable SHA image tag:

```sh
helm upgrade --install swiftdrop ./helm/swiftdrop \
  --namespace swiftdrop-staging \
  -f ./helm/swiftdrop/values-staging.yaml \
  --set-string global.imageTag=sha-58ceb54 \
  --history-max 10 \
  --wait --timeout 5m
```

Check release history or roll back to a previous healthy revision:

```sh
helm history swiftdrop -n swiftdrop-staging
helm rollback swiftdrop <REVISION> -n swiftdrop-staging --wait --timeout 5m
```

---

## 5. Configure GitHub Actions CD (`infra-cd.yml`)

`infra-cd.yml` deploys via `helm upgrade --install swiftdrop ./helm/swiftdrop` after pre-flight checking that the target Namespace and every external Secret referenced by the overlay exist. On failure, it captures sanitized rollout diagnostics (`scripts/kubernetes_diagnostics.py`) before rolling back to the previous deployed Helm revision (if one exists).

In `SwiftDrop-Group09/swiftdrop-infra` GitHub repository settings:
1. Create the `staging` Environment (`production` is optional for future second-cluster expansion).
2. Add environment secrets:
   - `KUBECONFIG`: Contents of `/etc/rancher/k3s/k3s.yaml` with `127.0.0.1` replaced by the VM's public IP (ensure the kubeconfig identity has `secrets` CRUD RBAC in `swiftdrop-staging` for Helm release storage).
   - `GATEWAY_HEALTH_URL`: e.g. `http://api.swiftdrop.example.com/health` (or `http://<VM_PUBLIC_IP>/health` with Host header).
3. **Branching & Release Flow (`dev` → `main`)**:
   - **`dev` branch**: integration-only (`backend-ci.yml` / `infra-ci.yml` validation, no GHCR push or cluster deployment).
   - **`main` branch (`swiftdrop-backend`)**: merging `dev` → `main` builds and pushes `sha-<7hex>` + `latest` to GHCR and dispatches `infra-cd.yml` (`INFRA_DISPATCH_TOKEN` secret) to deploy to **`staging`** (`swiftdrop-staging`).
   - **`main` branch (`swiftdrop-infra`, `helm/**` changes)**: `helm-publish.yml` packages and pushes `oci://ghcr.io/swiftdrop-group09/charts/swiftdrop:<version>-main.<run>` to GHCR, and `infra-cd.yml` deploys chart updates to `staging` while preserving the running `global.imageTag`.
   - **Git Release Tags (`v1.3.0`, `v1.3`)**:
     - Tagging `swiftdrop-backend` builds SemVer GHCR images (`:v1.3.0`) and dispatches `infra-cd.yml` to `staging`.
     - Tagging `swiftdrop-infra` publishes `oci://ghcr.io/swiftdrop-group09/charts/swiftdrop:1.3.0` (`helm-publish.yml`) and deploys `:v1.3.0` images to `staging` (`infra-cd.yml`).
4. **Manual / OCI CD**: Run **Actions → Infra CD → Run workflow**, choose `staging` (or `production`), leave `image_tag` blank to keep the currently deployed tag (or enter `sha-...` / `v1.3.0`), and optionally specify `chart_version` to deploy a packaged OCI chart from GHCR.

---

## 6. Frontend on Vercel

Connect `SwiftDrop-Group09/swiftdrop-frontend` to Vercel:
- **Framework Preset**: Vite / React Router
- **Environment Variable**: `VITE_API_BASE_URL=http://api.swiftdrop.example.com` (or your staging/prod Gateway URL)
- `vercel.json` handles SPA client-side routing rewrites automatically.

---

## 7. Lightweight Monitoring & Cost Control

- **Workload & Pod Status**: `kubectl get pods -n swiftdrop-prod`
- **Resource Utilization**: `kubectl top pods -n swiftdrop-prod` and `kubectl top nodes`
- **Application Logs**: `kubectl logs -n swiftdrop-prod deployment/gateway --tail=100`
- **Billing Alerts**: Enable budget alerts in OCI Billing / AWS Budgets to guard against accidental paid resource usage.
