#!/bin/bash
# ローカル (Git Bash) から EC2 Instance Connect Endpoint 経由で EC2 に入り、remote-test.sh を実行する。
# 使い方: scripts/run-remote-test.sh            # EC2 上でトークン取得から ALB 検証まで
#         TOKEN=xxx scripts/run-remote-test.sh  # 渡したトークンで ALB 検証だけ (create_vpce=false 用)
set -euo pipefail
cd "$(dirname "$0")/.."

REGION=$(terraform output -raw region)
IID=$(terraform output -raw instance_id)
ALB=$(terraform output -raw alb_dns_name)
CLIENT_ID=$(terraform output -raw client_id)
CLIENT_SECRET=$(terraform output -raw client_secret)
SCOPE=$(terraform output -raw scope)
APIGW_JWKS_URL=$(terraform output -raw apigw_jwks_url 2>/dev/null || true)
APIGW_VPCE_JWKS_URL=$(terraform output -raw apigw_vpce_jwks_url 2>/dev/null || true)
ALB_JWKS=$(terraform output -raw alb_jwks_endpoint 2>/dev/null || true)

KEY_DIR=$(mktemp -d)
trap 'rm -rf "$KEY_DIR"' EXIT
ssh-keygen -t ed25519 -N '' -q -f "$KEY_DIR/key"

# 一時公開鍵を 60 秒だけ登録
aws ec2-instance-connect send-ssh-public-key --region "$REGION" \
  --instance-id "$IID" --instance-os-user ec2-user \
  --ssh-public-key "$(cat "$KEY_DIR/key.pub")" --query Success --output text >/dev/null

remote_env="REGION=$(printf %q "$REGION") ALB=$(printf %q "$ALB") CLIENT_ID=$(printf %q "$CLIENT_ID")"
remote_env+=" CLIENT_SECRET=$(printf %q "$CLIENT_SECRET") SCOPE=$(printf %q "$SCOPE")"
[ -n "${TOKEN:-}" ] && remote_env+=" TOKEN=$(printf %q "$TOKEN")"
[ -n "$APIGW_JWKS_URL" ] && remote_env+=" APIGW_JWKS_URL=$(printf %q "$APIGW_JWKS_URL") ALB_JWKS=$(printf %q "$ALB_JWKS")"
[ -n "$APIGW_VPCE_JWKS_URL" ] && remote_env+=" APIGW_VPCE_JWKS_URL=$(printf %q "$APIGW_VPCE_JWKS_URL")"

ssh -i "$KEY_DIR/key" \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
  -o ProxyCommand="aws ec2-instance-connect open-tunnel --region $REGION --instance-id $IID" \
  "ec2-user@$IID" "$remote_env bash -s" < scripts/remote-test.sh
