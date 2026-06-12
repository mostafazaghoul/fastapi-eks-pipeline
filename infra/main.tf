###############################################################################
# main.tf — AWS EKS CI/CD Pipeline Infrastructure
#
# Provisions a complete, production-ready EKS environment:
#   - S3 + DynamoDB for remote Terraform state management
#   - VPC with public and private subnets across two AZs
#   - NAT Gateway so private worker nodes can reach the internet
#   - EKS cluster with a managed node group in private subnets
#   - ECR repository with image scanning and a lifecycle policy
#
# Workspace usage:
#   terraform workspace new staging
#   terraform workspace new production
#   terraform workspace select staging
#
# Bootstrap order (first-time setup — see README for full walkthrough):
#   1. Comment out the backend "s3" block, run:
#        terraform init
#        terraform apply -target=aws_s3_bucket.terraform_state \
#                        -target=aws_s3_bucket_versioning.terraform_state \
#                        -target=aws_s3_bucket_server_side_encryption_configuration.terraform_state \
#                        -target=aws_s3_bucket_public_access_block.terraform_state \
#                        -target=aws_dynamodb_table.terraform_locks
#   2. Restore the backend block, fill in backend.hcl, then run:
#        terraform init -backend-config=backend.hcl -migrate-state
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Partial backend configuration — bucket, region, and dynamodb_table are
  # supplied at init time via backend.hcl so no secrets live in source control.
  backend "s3" {
    key     = "eks-pipeline/terraform.tfstate"
    encrypt = true
  }
}

provider "aws" {
  region = var.aws_region

  # Every resource automatically receives these tags, reducing per-resource
  # boilerplate and making cost allocation filters trivial in AWS Cost Explorer.
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = terraform.workspace
      ManagedBy   = "terraform"
    }
  }
}

###############################################################################
# Locals — workspace-driven configuration
###############################################################################

locals {
  env          = terraform.workspace
  cluster_name = "${var.project_name}-${local.env}"

  # Node group parameters differ per workspace to keep staging costs low
  # while production has the headroom to handle real traffic.
  node_config = {
    staging = {
      desired_size   = 1
      min_size       = 1
      max_size       = 2
      instance_types = ["t3.small"]
    }
    production = {
      desired_size   = 2
      min_size       = 2
      max_size       = 5
      instance_types = ["t3.medium"]
    }
  }

  # Falls back to staging config for any unrecognised workspace name so that
  # ad-hoc workspaces (e.g. "feature-x") do not accidentally provision large nodes.
  current = try(local.node_config[local.env], local.node_config["staging"])
}

###############################################################################
# Remote State Backend — S3 Bucket + DynamoDB Lock Table
###############################################################################

resource "aws_s3_bucket" "terraform_state" {
  bucket = var.state_bucket_name

  # Guard against accidentally destroying the bucket that holds all state.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket                  = aws_s3_bucket.terraform_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_dynamodb_table" "terraform_locks" {
  name         = var.state_lock_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}

###############################################################################
# Networking — VPC, Subnets, Internet Gateway, NAT Gateway, Route Tables
###############################################################################

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # Required for EKS worker nodes to resolve the API endpoint.

  tags = {
    Name = "${local.cluster_name}-vpc"
  }
}

# Public subnets — one per AZ. Host the NAT Gateway and internet-facing load
# balancers. EKS worker nodes do NOT run here.
resource "aws_subnet" "public" {
  count = length(var.availability_zones)

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index + 1)
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name                                          = "${local.cluster_name}-public-${count.index + 1}"
    "kubernetes.io/role/elb"                      = "1"
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
  }
}

# Private subnets — EKS worker nodes live here. No direct inbound internet
# access; outbound traffic is routed through the NAT Gateway.
resource "aws_subnet" "private" {
  count = length(var.availability_zones)

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 10)
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name                                          = "${local.cluster_name}-private-${count.index + 1}"
    "kubernetes.io/role/internal-elb"             = "1"
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.cluster_name}-igw"
  }
}

# A single NAT Gateway is sufficient for this workload. For high-availability
# production environments with strict SLAs, add one NAT Gateway per AZ.
resource "aws_eip" "nat" {
  domain     = "vpc"
  depends_on = [aws_internet_gateway.main]

  tags = {
    Name = "${local.cluster_name}-nat-eip"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  depends_on = [aws_internet_gateway.main]

  tags = {
    Name = "${local.cluster_name}-nat"
  }
}

# Public route table — default route exits via the Internet Gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${local.cluster_name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private route table — default route exits via the NAT Gateway so worker
# nodes can pull images from ECR without being reachable from the internet.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${local.cluster_name}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  count = length(aws_subnet.private)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

###############################################################################
# EKS — Cluster IAM Role, Cluster, Node IAM Role, Managed Node Group
###############################################################################

# --- Cluster IAM Role ---

data "aws_iam_policy_document" "eks_cluster_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_cluster" {
  name               = "${local.cluster_name}-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.eks_cluster_assume_role.json
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# --- EKS Cluster ---

resource "aws_eks_cluster" "main" {
  name     = local.cluster_name
  version  = var.kubernetes_version
  role_arn = aws_iam_role.eks_cluster.arn

  vpc_config {
    subnet_ids = aws_subnet.private[*].id

    # Both endpoints enabled so engineers can reach the cluster from their
    # workstations during initial setup. Set endpoint_public_access = false
    # once a VPN or bastion host is in place.
    endpoint_private_access = true
    endpoint_public_access  = true
  }

  # Capture API, audit, and authenticator logs in CloudWatch for compliance
  # and incident investigation.
  enabled_cluster_log_types = ["api", "audit", "authenticator"]

  depends_on = [aws_iam_role_policy_attachment.eks_cluster_policy]
}

# --- Node Group IAM Role ---

data "aws_iam_policy_document" "eks_node_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eks_node" {
  name               = "${local.cluster_name}-node-role"
  assume_role_policy = data.aws_iam_policy_document.eks_node_assume_role.json
}

resource "aws_iam_role_policy_attachment" "eks_worker_node_policy" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "eks_cni_policy" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# Nodes need read access to ECR to pull the application image at startup.
resource "aws_iam_role_policy_attachment" "ecr_read_only" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# --- Managed Node Group ---

resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.cluster_name}-nodes"
  node_role_arn   = aws_iam_role.eks_node.arn
  subnet_ids      = aws_subnet.private[*].id
  instance_types  = local.current.instance_types

  scaling_config {
    desired_size = local.current.desired_size
    min_size     = local.current.min_size
    max_size     = local.current.max_size
  }

  # Allow rolling updates to proceed even if one node is unavailable.
  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_worker_node_policy,
    aws_iam_role_policy_attachment.eks_cni_policy,
    aws_iam_role_policy_attachment.ecr_read_only,
  ]
}

###############################################################################
# ECR — Container Registry
###############################################################################

resource "aws_ecr_repository" "app" {
  name                 = var.ecr_repository_name
  image_tag_mutability = "MUTABLE"

  # Automatically scan every image on push for known CVEs.
  image_scanning_configuration {
    scan_on_push = true
  }
}

# Retain only the 10 most recent images to cap storage costs.
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Retain only the 10 most recent images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}
