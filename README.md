# aws-eks-cicd-pipeline

A production-grade CI/CD pipeline that builds, tests, scans, and deploys a containerised Python API to Amazon EKS. Every push triggers automated testing and a Trivy vulnerability scan; merges to `main` automatically promote to staging, then gate on a manual approval before reaching production. Infrastructure is fully codified in Terraform with separate workspaces for each environment, and the Kubernetes deployment is managed through a Helm chart with environment-specific values.

---

## Architecture

```mermaid
flowchart TD
    dev([Developer])

    subgraph GitHub
        repo[Repository]
        ci[CI Workflow\nany branch push]
        cd[CD Workflow\nmain merge only]
    end

    subgraph AWS
        ecr[(Amazon ECR)]

        subgraph eks-staging [EKS — Staging Cluster]
            stg[todo-api\nnamespace: staging]
        end

        subgraph eks-prod [EKS — Production Cluster]
            prd[todo-api\nnamespace: production]
        end
    end

    approval{Manual Approval\nGitHub Environment Gate}

    dev       -->|git push|           repo
    repo      -->|triggers|           ci
    ci        -->|pytest|             ci
    ci        -->|docker build|       ci
    ci        -->|trivy scan|         ci
    ci        -->|push image SHA|     ecr

    repo      -->|merge to main|      cd
    cd        -->|helm upgrade|       stg
    stg       -->|success|            approval
    approval  -->|approved|           prd

    ecr       -.->|image pull|        stg
    ecr       -.->|image pull|        prd
```

---

## Repository Layout

```
.
├── app/
│   ├── main.py                 FastAPI application (health + CRUD todos)
│   ├── tests/                  pytest unit tests
│   ├── Dockerfile              Multi-stage, non-root, python:3.12-slim
│   ├── .dockerignore
│   └── requirements.txt        Pinned dependencies
├── infra/
│   ├── main.tf                 VPC, EKS, ECR, S3/DynamoDB state backend
│   ├── variables.tf
│   ├── outputs.tf
│   └── terraform.tfvars.example
├── k8s/
│   └── chart/
│       ├── Chart.yaml
│       ├── values.yaml          Base defaults
│       ├── values.staging.yaml  Staging overrides (1 replica, small limits)
│       ├── values.production.yaml  Production overrides (2 replicas, HPA ×10, anti-affinity)
│       └── templates/
│           ├── deployment.yaml
│           ├── service.yaml
│           ├── hpa.yaml         autoscaling/v2
│           └── serviceaccount.yaml
└── .github/
    └── workflows/
        ├── ci.yml               Test → Build → Scan → Push
        └── cd.yml               Deploy staging → Approval gate → Deploy production
```

---

## Prerequisites

| Tool | Minimum version | Install guide |
|------|----------------|---------------|
| AWS CLI | v2.x | https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html |
| Terraform | 1.6.0 | https://developer.hashicorp.com/terraform/install |
| kubectl | 1.30 | https://kubernetes.io/docs/tasks/tools/ |
| Helm | 3.15 | https://helm.sh/docs/intro/install/ |
| Docker | 24.x | https://docs.docker.com/engine/install/ |

You also need:

- An AWS account with permissions to create VPCs, EKS clusters, ECR repositories, S3 buckets, DynamoDB tables, and IAM roles.
- A GitHub account and a fork of this repository.

---

## Setup — From Scratch

### 1. Clone and configure AWS credentials

```bash
git clone https://github.com/<your-handle>/aws-eks-cicd-pipeline.git
cd aws-eks-cicd-pipeline

# Configure the AWS CLI with a user that has AdministratorAccess
# (scope this down to least-privilege before sharing the account).
aws configure
```

### 2. Create the Terraform variable files

```bash
cd infra

# Copy and fill in your values
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars — at minimum set state_bucket_name to something globally unique.

# Create the backend config (gitignored)
cat > backend.hcl <<EOF
bucket         = "<your-unique-bucket-name>"   # must match state_bucket_name in terraform.tfvars
region         = "us-east-1"
dynamodb_table = "terraform-state-lock"
EOF
```

### 3. Bootstrap the remote state backend

The S3 bucket and DynamoDB table must exist before Terraform can use them as a backend. Bootstrap them with local state first:

```bash
# Step 1 — initialise with a local backend
cd infra
terraform init

# Step 2 — create only the state backend resources
terraform apply \
  -target=aws_s3_bucket.terraform_state \
  -target=aws_s3_bucket_versioning.terraform_state \
  -target=aws_s3_bucket_server_side_encryption_configuration.terraform_state \
  -target=aws_s3_bucket_public_access_block.terraform_state \
  -target=aws_dynamodb_table.terraform_locks

# Step 3 — re-initialise using the remote backend and migrate the local state
terraform init -backend-config=backend.hcl -migrate-state
```

### 4. Deploy the staging infrastructure

```bash
cd infra

terraform workspace new staging
terraform workspace select staging
terraform apply
```

Take note of the outputs — you will need them in later steps:

```bash
terraform output eks_cluster_name      # e.g. eks-pipeline-staging
terraform output ecr_repository_url   # e.g. 123456789.dkr.ecr.us-east-1.amazonaws.com/todo-api
```

### 5. Deploy the production infrastructure

```bash
terraform workspace new production
terraform workspace select production
terraform apply
```

> **ECR note:** The ECR repository is created by the staging workspace. When you apply the production workspace it will encounter a conflict on `aws_ecr_repository.app` because the repository already exists. Import it instead:
> ```bash
> terraform import aws_ecr_repository.app todo-api
> ```
> After importing, `terraform apply` will succeed and the production workspace will manage the shared repository going forward.

### 6. Configure kubectl for both clusters

```bash
# Staging
aws eks update-kubeconfig \
  --region us-east-1 \
  --name eks-pipeline-staging \
  --alias staging

# Production
aws eks update-kubeconfig \
  --region us-east-1 \
  --name eks-pipeline-production \
  --alias production
```

### 7. Set up GitHub Actions secrets

Go to **GitHub → Repository → Settings → Secrets and variables → Actions**.

Add the following **repository-level** secrets:

| Secret | Value |
|--------|-------|
| `AWS_ACCESS_KEY_ID` | IAM access key ID |
| `AWS_SECRET_ACCESS_KEY` | IAM secret access key |
| `ECR_REPOSITORY` | ECR repo name, e.g. `todo-api` |

Then set **environment-level** secrets so staging and production each point to their own cluster. Go to **Settings → Environments**, create `staging` and `production`, and add to each:

| Secret | Staging value | Production value |
|--------|--------------|-----------------|
| `AWS_REGION` | `us-east-1` | `us-east-1` |
| `EKS_CLUSTER_NAME` | `eks-pipeline-staging` | `eks-pipeline-production` |

Environment-level secrets override repository-level secrets for the duration of that job, so the same `${{ secrets.EKS_CLUSTER_NAME }}` expression resolves to the correct cluster in each environment.

### 8. Configure the production approval gate

In **Settings → Environments → production → Required reviewers**, add the GitHub usernames that are allowed to approve production deployments. The `deploy-production` job will pause and show a **"Review pending"** banner until one of them clicks Approve.

---

## Triggering a Deployment

### CI — runs automatically on every push

```bash
git checkout -b feature/my-change
# make changes
git push origin feature/my-change
# CI runs: pytest → docker build → trivy scan → ecr push
```

### CD — runs automatically on merge to main

```bash
git checkout main
git merge feature/my-change
git push origin main
# CD runs: helm upgrade staging → waits for approval → helm upgrade production
```

---

## Staging → Production Promotion Flow

```
1. Developer merges PR to main
         │
         ▼
2. CD workflow starts — deploy-staging job runs
         │
         ▼
3. helm upgrade --install --atomic --wait
   deploys the exact image SHA from the merged commit
   to the staging EKS cluster, namespace: staging
         │
         ▼
4. Staging rollout verified (kubectl rollout status)
         │
         ▼
5. deploy-production job enters "Review pending" state ◄──── reviewer notified
         │
         │  Reviewer checks staging (logs, smoke tests, metrics)
         │  and clicks Approve in GitHub Actions UI
         ▼
6. helm upgrade --install --atomic --wait
   deploys the SAME image SHA to the production EKS cluster,
   namespace: production — no rebuild, no ambiguity
         │
         ▼
7. Production rollout verified
```

The `--atomic` flag means Helm automatically rolls back to the previous release if pods fail to become ready within the timeout. No manual intervention required for a failed deploy.

---

## Estimated AWS Cost

Costs below reflect **on-demand pricing in us-east-1** as of mid-2025. Actual costs will vary with data transfer and CloudWatch log volume.

| Resource | Staging | Production | Notes |
|----------|---------|------------|-------|
| EKS control plane | $0.10 / hr | $0.10 / hr | Per cluster |
| EC2 worker nodes | $0.021 / hr | $0.083 / hr | 1× t3.small vs 2× t3.medium |
| NAT Gateway | $0.045 / hr | $0.045 / hr | One per VPC; plus data charges |
| ECR storage | — | shared | First 500 MB free |
| S3 + DynamoDB state | < $0.01 / hr | shared | Negligible |
| **Totals** | **≈ $0.17 / hr** | **≈ $0.23 / hr** | |
| **Both environments running** | | **≈ $0.40 / hr** | **≈ $288 / month** |

> **Tip:** Destroy the staging workspace when it is not in use — it accounts for roughly 40 % of the combined cost.

---

## Teardown

Delete Kubernetes workloads first to ensure cloud load balancers provisioned by the cluster are removed before Terraform tries to destroy the VPC.

```bash
# Remove application namespaces from both clusters
kubectl config use-context staging
kubectl delete namespace staging --ignore-not-found

kubectl config use-context production
kubectl delete namespace production --ignore-not-found

# Destroy production infrastructure
cd infra
terraform workspace select production
terraform destroy

# Destroy staging infrastructure
terraform workspace select staging
terraform destroy

# Destroy the state backend (last step — contains all Terraform state)
# You must first remove the prevent_destroy lifecycle rule from
# aws_s3_bucket.terraform_state in main.tf, then:
terraform destroy \
  -target=aws_dynamodb_table.terraform_locks \
  -target=aws_s3_bucket_public_access_block.terraform_state \
  -target=aws_s3_bucket_server_side_encryption_configuration.terraform_state \
  -target=aws_s3_bucket_versioning.terraform_state \
  -target=aws_s3_bucket.terraform_state
```

> After `terraform destroy` completes, verify in the AWS console that no EC2 instances, load balancers, or NAT Gateways remain — orphaned resources will continue to accrue charges.
