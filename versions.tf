terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # ALB の jwt-validation アクションに対応した版 (6.74.0 で validate 済み)
      version = ">= 6.22"
    }
    # hashicorp/aws (6.74.0 時点) が ALLOW_CLIENT_TOKEN_AUTH 未対応のため、アプリクライアントだけ awscc で作る
    awscc = {
      source  = "hashicorp/awscc"
      version = "~> 1.111"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0"
    }
  }
}

provider "awscc" {
  region = var.region
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = var.name
      Purpose = "poc"
    }
  }
}
