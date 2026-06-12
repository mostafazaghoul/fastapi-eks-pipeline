###############################################################################
# variables.tf — Input Variables
#
# All sensitive or environment-specific values are declared here.
# Supply values in terraform.tfvars (never commit that file) or via -var flags.
###############################################################################

variable "aws_region" {
  description = "AWS region to deploy all resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short identifier prepended to every resource name and tag."
  type        = string
  default     = "eks-pipeline"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC. Must not overlap with any peered network."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "availability_zones" {
  description = "List of Availability Zones to spread subnets across. Minimum two required for EKS."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]

  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "At least two Availability Zones are required."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes control-plane version for the EKS cluster."
  type        = string
  default     = "1.30"
}

variable "ecr_repository_name" {
  description = "Name of the ECR repository that stores the application Docker image."
  type        = string
  default     = "todo-api"
}

variable "state_bucket_name" {
  description = "Globally unique S3 bucket name for Terraform remote state. Must be unique across all AWS accounts."
  type        = string
  # No default — this must be explicitly provided; there is no safe fallback.
}

variable "state_lock_table_name" {
  description = "DynamoDB table name used for Terraform state locking to prevent concurrent applies."
  type        = string
  default     = "terraform-state-lock"
}
