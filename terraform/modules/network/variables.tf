variable "name" {
  type        = string
  description = "Name prefix for VPC resources."
}

variable "cidr" {
  type        = string
  description = "VPC CIDR block."
}

variable "az_count" {
  type        = number
  description = "Number of availability zones to use (2 or 3)."
  default     = 3
  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "single_nat_gateway" {
  type        = bool
  description = "One shared NAT gateway (cheaper, single point of failure). false gives one per AZ."
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
