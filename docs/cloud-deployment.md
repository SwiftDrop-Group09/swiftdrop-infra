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
1. Create two Environments: `staging` and `production`.
2. In each environment, add secrets:
   - `KUBECONFIG`: Contents of `/etc/rancher/k3s/k3s.yaml` with `127.0.0.1` replaced by the VM's public IP (ensure the kubeconfig identity has `secrets` CRUD RBAC in the target namespace for Helm release storage).
   - `GATEWAY_HEALTH_URL`: e.g. `http://api.swiftdrop.example.com/health` (or `http://<VM_PUBLIC_IP>/health` with Host header).
3. **Automatic Staging Dispatch CD**: In `SwiftDrop-Group09/swiftdrop-backend` secrets, add `INFRA_DISPATCH_TOKEN` (a fine-grained PAT with `Contents: Read` and `Actions: Write` / `Metadata: Read` on `swiftdrop-infra`) so pushing to `main` automatically dispatches `infra-cd.yml` to `staging`.
4. **Automatic Git Tag CD (`swiftdrop-infra`)**: Pushing an annotated or lightweight Git tag on `swiftdrop-infra` triggers `infra-cd.yml` directly once matching GHCR backend images exist:
   - `vX.Y.Z-staging` or `vX.Y-staging` (e.g. `git tag v1.2.0-staging && git push origin v1.2.0-staging`) → strips `-staging` and deploys image tag `v1.2.0` to **`staging`** (`swiftdrop-staging`).
   - `vX.Y.Z` or `vX.Y` (e.g. `git tag v1.2.0 && git push origin v1.2.0`) → deploys image tag `v1.2.0` to **`production`** (`swiftdrop-prod`).
5. **Manual CD**: Run **Actions → Infra CD → Run workflow**, select `staging` or `production`, and enter an immutable image tag from `backend-images.yml` (e.g. `sha-99dbc98` or `v1.2.0`).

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
