variable "region" {
  type        = string
  description = "AWS region for the state bucket and the deploy role."
  default     = "ap-southeast-1"
}

variable "project" {
  type        = string
  description = "Short name used in resource names."
  default     = "devops-challenge-2025"
}

variable "github_repository" {
  type        = string
  description = "owner/name of the GitHub repository allowed to deploy."
  default     = "avsk-net/devops-challenge-2025"
}
