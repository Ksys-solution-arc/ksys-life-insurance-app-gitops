# ksys-life-insurance-app-gitops

Runs the KSYS Life Insurance application on EKS: the six services and the portal pages, as one
Helm chart deployed by Argo CD. No `kubectl apply` by hand: merging to `main` is the deployment.

| Repository | Owns |
| --- | --- |
| `ksys-Life-insurance-app-code` | Source code; its CI builds and pushes images to ECR (`ksys-life/<service>:<sha>`) |
| `ksys-life-insurance-infrastructure` | AWS: EKS, RDS, ECR, IAM roles (Pod Identity for `ksys-app`, `ksys-db-migrate`) |
| `ksys-life-insurance-platform-addon` | Argo CD, Kong (Konnect), Istio ambient, External Secrets, the `ksys` namespace, and the Argo CD Application that deploys **this** repository |
| **`ksys-life-insurance-app-gitops`** (this) | What runs in namespace `ksys`: Deployments, Services, autoscaling, database setup |

## What runs

```text
CloudFront ─► ALB ─► Kong ──/api/customers──────► customer-service:8081      (Java)
                         ├──/api/policies───────► policy-service:8082        (.NET)
                         ├──/api/premiums───────► premium-service:8083       (Python)
                         ├──/api/payments───────► payment-service:8084       (Go)
                         ├──/api/claims─────────► claims-service:8085        (Node.js)
                         ├──/api/notifications──► notification-service:8086  (Rust)
                         └──/ (everything else)─► frontend:80                (NGINX, both portals)
                                                    │
                               all in namespace ksys, encrypted between pods by Istio ambient
                                                    ▼
                                    RDS PostgreSQL: one database + login per service
```

| Piece | How |
| --- | --- |
| Images | `<account>.dkr.ecr.us-east-1.amazonaws.com/ksys-life/<service>:<tag>`; tag per service and environment in `environments/<env>/values.yaml` |
| Database password | Secrets Manager `ksys-<env>/app/db-password` → External Secrets → Secret `ksys-db` → each service's own setting (`SPRING_DATASOURCE_*`, `ConnectionStrings__PolicyDb`, `DATABASE_URL`) |
| Database setup | Job `ksys-db-init` before every sync: creates any missing database and login, sets the current password. It alone reads the RDS master secret (service account `ksys-db-migrate`) |
| AWS access | EKS Pod Identity on service accounts `ksys-app` and `ksys-db-migrate`; no keys in pods |
| Encryption | TLS to RDS (`sslmode=require`; `no-verify` for Node.js, which means the same); mTLS between pods by Istio ambient |
| Portals | `frontend` serves the customer portal on `<domain>` and the staff portal on `staff.<domain>`, chosen by the `X-Ksys-Viewer-Host` header CloudFront sets |
| Security | Non-root users, read-only root filesystem, no Linux capabilities, `RuntimeDefault` seccomp |
| prod | At least 2 pods per service across zones, CPU autoscaling (2–6), PodDisruptionBudgets |

## Layout

```text
charts/ksys-app/
  values.yaml               shared defaults: one entry per service (port, user, database, env)
  files/db-init.sh          database setup script (run by the ksys-db-init Job)
  templates/                Deployments, Services, HPA + PDB, ServiceAccounts, ExternalSecret, Job
environments/
  dev/values.yaml           dev: registry, RDS address, image tags
  prod/values.yaml          prod: same, plus autoscaling and bigger requests
.github/CODEOWNERS          who must approve: developers (dev), release managers (prod), platform (chart)
```

## Setup (once per environment)

1. **Fill in the values**: in `environments/<env>/values.yaml`, replace every `REPLACE_...` value:

   | Value | From |
   | --- | --- |
   | `image.registry` | `<account id of the ECR account>.dkr.ecr.us-east-1.amazonaws.com/ksys-life` |
   | `database.host` | infrastructure `terraform output rds_address` |
   | `database.init.masterSecretArn` | infrastructure `terraform output rds_master_secret_arn` |
   | `services.*.image.tag` (prod) | the commit SHAs tested in dev |

   Check none are left: `grep -rn REPLACE environments/`
2. **Set the database password**, if not done yet (infrastructure README, step 5):
   `aws secretsmanager put-secret-value --secret-id ksys-<env>/app/db-password --secret-string "$(openssl rand -hex 24)"`
3. **Let Argo CD read this repository**: add a read-only deploy key on this repository and apply
   its credentials Secret in the cluster (see `bootstrap/argocd/repo-credentials.example.yaml` in
   the platform-addon repository; use `name: repo-ksys-life-insurance-app-gitops` and this
   repository's URL).
4. **Images exist**: the app CI has pushed every service and `frontend` to ECR at least once.
5. Argo CD (Application `ksys-app`, wave 5 of the platform-addon repository) deploys the rest:
   database setup first, then the services.

## Releasing a new version

Every deployment is a pull request in this repository. Nobody edits `main` directly.

```text
Developer merges code in the app repository (main)
   │
   ▼  app CI: build, test, scan, push ksys-life/claims-service:a1b2c3d to ECR
   │
   ▼  app CI opens PR #1 here: environments/dev/values.yaml  claims-service -> a1b2c3d
   │     approved by a developer (CODEOWNERS: ksys-developers) -> merge
   ▼
Argo CD deploys to DEV  ->  team tests
   │
   ▼  app repository: Actions > "Promote to prod" > service claims-service
   │     opens PR #2 here: environments/prod/values.yaml  claims-service -> a1b2c3d
   │     (always the version dev runs now; a version that skipped dev is refused)
   │     approved by a release manager (CODEOWNERS: ksys-release-managers) -> merge
   ▼
Argo CD deploys to PROD
```

| Step | Who | Where |
| --- | --- | --- |
| Dev PR | App CI, automatically after each image push on `main` | Opened by the `ksys-gitops-bot` GitHub App |
| Dev approval | A developer | Pull request in this repository |
| Prod PR | Anyone allowed to run workflows in the app repository | Actions → **Promote to prod** in the app repository |
| Prod approval | A release manager | Pull request in this repository |
| Rollback | A release manager | Revert the prod pull request |

Each PR changes one service in one environment, so prod gets exactly the service that was
approved, never other work that is still in dev. The workflows live in the app and central CI
repositories; this repository has no GitHub Actions.

## Approvals (one-time GitHub setup)

**1. Teams** (Organization → Teams): `ksys-developers`, `ksys-release-managers`, `ksys-platform`,
each with **Write** access to this repository. Use your own team names in `.github/CODEOWNERS`.

**2. Ruleset on `main`** (this repository → Settings → Rules → Rulesets → New branch ruleset):

| Setting | Value |
| --- | --- |
| Target | Default branch |
| Restrict deletions | on |
| Block force pushes | on |
| Require a pull request before merging | on |
| Required approvals | 1 |
| Dismiss stale pull request approvals when new commits are pushed | on |
| Require review from Code Owners | on |
| Require approval of the most recent reviewable push | on |
| Bypass list | empty (nobody, not even admins, skips the approvals) |

**3. GitHub App `ksys-gitops-bot`** (Organization → Settings → Developer settings → GitHub Apps → New):

| Setting | Value |
| --- | --- |
| Webhook | off |
| Repository permissions | Contents: Read and write · Pull requests: Read and write (Metadata: Read is added automatically) |
| Where can it be installed | Only on this account |
| Install | Organization → Install → **Only select repositories** → `ksys-life-insurance-app-gitops` |

Then, in the organization (Settings → Secrets and variables → Actions), for the app repository:

| Kind | Name | Value |
| --- | --- | --- |
| Variable | `GITOPS_APP_ID` | the App ID (App settings → General) |
| Secret | `GITOPS_APP_PRIVATE_KEY` | a private key (App settings → Private keys → Generate) |

The app can only open branches and pull requests here; the ruleset still requires a human
approval before anything reaches `main`.

**4. Optional: auto-merge for dev** (Settings → General → Allow auto-merge): with `auto-merge: true`
on the app CI's dev job, dev PRs merge by themselves as soon as a developer approves.

## Changing settings

| Change | Where |
| --- | --- |
| Replicas, CPU/memory, autoscaling for one service | `services.<name>` in `environments/<env>/values.yaml` |
| The same for every service | `defaults` in `environments/<env>/values.yaml` |
| A service's environment variable | `services.<name>.env` in `charts/ksys-app/values.yaml` (all environments) |
| A new service | an entry under `services` in `charts/ksys-app/values.yaml` + an image tag per environment, an ECR repository (infrastructure), a Kong route (platform-addon `konnect/`) |

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `ksys-app` stuck, Job `ksys-db-init` failing | `kubectl -n ksys logs job/ksys-db-init --all-containers` (wrong RDS address or master secret ARN, password not set) |
| Pods `ImagePullBackOff` | the tag exists in ECR? `image.registry` correct? |
| Pods `CreateContainerConfigError` | Secret `ksys-db` missing: `kubectl -n ksys get externalsecret ksys-db` |
| Service not ready | `kubectl -n ksys logs deploy/<service>`; health check is `GET /health` (`/healthz` for frontend) |
