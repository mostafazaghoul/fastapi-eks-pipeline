###############################################################################
# outputs.tf — Exported Values
#
# These values are referenced by downstream tooling:
#   - CI/CD pipelines read ecr_repository_url to push images
#   - kubectl and Helm reference eks_cluster_name and eks_cluster_endpoint
#   - Helm values files reference private_subnet_ids for internal load balancers
###############################################################################

output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets (used by internet-facing load balancers)."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of the private subnets (used by EKS worker nodes and internal load balancers)."
  value       = aws_subnet.private[*].id
}

output "eks_cluster_name" {
  description = "EKS cluster name — pass to 'aws eks update-kubeconfig --name <value>'."
  value       = aws_eks_cluster.main.name
}

output "eks_cluster_endpoint" {
  description = "URL of the Kubernetes API server."
  value       = aws_eks_cluster.main.endpoint
}

output "eks_cluster_certificate_authority" {
  description = "Base64-encoded certificate authority data for the cluster."
  value       = aws_eks_cluster.main.certificate_authority[0].data
  sensitive   = true
}

output "ecr_repository_url" {
  description = "Full ECR repository URL — used in Docker build/push commands and Helm values."
  value       = aws_ecr_repository.app.repository_url
}

output "state_bucket_name" {
  description = "S3 bucket holding all Terraform state files."
  value       = aws_s3_bucket.terraform_state.bucket
}

output "state_lock_table_name" {
  description = "DynamoDB table used for Terraform state locking."
  value       = aws_dynamodb_table.terraform_locks.name
}

output "nat_gateway_ip" {
  description = "Public IP of the NAT Gateway — useful for allowlisting in third-party services."
  value       = aws_eip.nat.public_ip
}
