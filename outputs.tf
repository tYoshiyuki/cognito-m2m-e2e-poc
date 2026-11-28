output "region" {
  value = var.region
}

output "instance_id" {
  value = aws_instance.test.id
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "user_pool_id" {
  value = aws_cognito_user_pool.this.id
}

output "client_id" {
  value = awscc_cognito_user_pool_client.client.client_id
}

output "client_secret" {
  value     = awscc_cognito_user_pool_client.client.client_secret
  sensitive = true
}

output "issuer" {
  value = local.issuer
}

output "jwks_endpoint" {
  value = local.jwks_endpoint
}

output "apigw_jwks_url" {
  value = local.apigw_jwks_url
}

output "apigw_vpce_jwks_url" {
  value = local.apigw_vpce_jwks_url
}

output "alb_jwks_endpoint" {
  value = local.alb_jwks_endpoint
}

output "scope" {
  value = join(" ", aws_cognito_resource_server.api.scope_identifiers)
}
