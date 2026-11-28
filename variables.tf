variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "name" {
  description = "リソース名のプレフィックス"
  type        = string
  default     = "m2m-e2e-poc"
}

variable "vpc_cidr" {
  type    = string
  default = "10.98.0.0/16"
}

variable "alb_jwks_source" {
  description = <<-EOT
    ALB の jwks_endpoint に何を指定するか
      cognito    : Cognito の JWKS を直接 (結果: 500 JWKSRequestTimeout)
      apigw      : Private API の通常ホスト名 <api-id>.execute-api... (結果: 562 JWKSRequestFailed、パブリック DNS で NXDOMAIN)
      apigw_vpce : Private API の VPCE 固有ホスト名 <api-id>-<vpce-id>.execute-api...
                   (パブリック DNS で VPCE のプライベート IP に解決される。結果: 200 成功)
      cognito_vpce : cognito-idp VPCE の DNS 名 vpce-xxx.cognito-idp.<region>.vpce.amazonaws.com を直接
                   (API Gateway なし。証明書 SAN に *.cognito-idp.<region>.vpce.amazonaws.com あり)
  EOT
  type        = string
  default     = "cognito_vpce"

  validation {
    condition     = contains(["cognito", "apigw", "apigw_vpce", "cognito_vpce"], var.alb_jwks_source)
    error_message = "alb_jwks_source は cognito / apigw / apigw_vpce / cognito_vpce のいずれか。"
  }
}

variable "create_vpce" {
  description = <<-EOT
    true : cognito-idp インターフェイス VPC エンドポイント (プライベート DNS 有効) を作る
    false: 作らない。ALB の JWKS 取得が VPC 内の経路 (VPCE) に依存しているかの切り分け用
           (この場合 EC2 からはトークンを取れないので、ローカルで取得したトークンを渡す)
  EOT
  type        = bool
  default     = true
}
