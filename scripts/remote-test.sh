#!/bin/bash
# EC2 上で実行される検証スクリプト (run-remote-test.sh が ssh 経由で流し込む)
# 必要な環境変数: REGION CLIENT_ID CLIENT_SECRET ALB SCOPE
# 任意: TOKEN (指定するとトークン取得を飛ばしてこれを使う。create_vpce=false の検証用)
set -u

EP="https://cognito-idp.${REGION}.amazonaws.com/"
section() { echo; echo "=== $*"; }
decode_payload() {
  python3 -c '
import sys, json, base64
p = sys.argv[1].split(".")[1]
p += "=" * (-len(p) % 4)
print(json.dumps(json.loads(base64.urlsafe_b64decode(p)), indent=2))' "$1"
}

section "1. 名前解決 (cognito-idp が VPCE の 10.98.x.x になっているか)"
getent hosts "cognito-idp.${REGION}.amazonaws.com" || echo "resolve failed"
getent hosts "$ALB" || echo "resolve failed"

section "2. インターネット到達性 (NG なら閉じた環境)"
if curl -s -m 5 -o /dev/null https://example.com; then
  echo "internet: reachable (unexpected)"
else
  echo "internet: NG (expected)"
fi

section "3. EC2 の認証情報 (IAM ロールなしの確認)"
curl -s -m 2 -o /dev/null -w "IMDS iam/security-credentials: HTTP %{http_code}\n" \
  -H "X-aws-ec2-metadata-token: $(curl -s -m 2 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')" \
  http://169.254.169.254/latest/meta-data/iam/security-credentials/

CLI_TOKEN=""
API_TOKEN=""
if [ -n "${TOKEN:-}" ]; then
  section "4-5. トークン取得はスキップ (TOKEN が渡された)"
else
  section "4. AWS CLI の get-client-token"
  aws --version 2>&1
  out=$(aws cognito-idp get-client-token 2>&1)
  if echo "$out" | grep -q "Invalid choice"; then
    echo "get-client-token: NOT supported by this CLI"
  else
    echo "get-client-token: supported"
    # 認証情報なしの EC2 では --no-sign-request が必要 (付けないと NoCredentials)
    out=$(aws cognito-idp get-client-token --no-sign-request --region "$REGION" \
      --client-id "$CLIENT_ID" --secret "$CLIENT_SECRET" --scopes "$SCOPE" \
      --query ClientAuthenticationResult --output json 2>&1)
    rc=$?
    if [ $rc -eq 0 ]; then
      CLI_TOKEN=$(echo "$out" | python3 -c 'import sys,json; print(json.load(sys.stdin)["AccessToken"])')
      echo "$out" | python3 -c 'import sys,json; d=json.load(sys.stdin); d["AccessToken"]=d["AccessToken"][:20]+"..."; print(json.dumps(d))'
    else
      echo "CLI failed (rc=$rc): $out"
    fi
  fi

  section "5. 生の API 呼び出し (curl、署名なし) で GetClientToken"
  resp=$(curl -s -m 10 -w '\nHTTP %{http_code}' -X POST "$EP" \
    -H 'Content-Type: application/x-amz-json-1.1' \
    -H 'X-Amz-Target: AWSCognitoIdentityProviderService.GetClientToken' \
    -d "{\"ClientId\":\"${CLIENT_ID}\",\"Secret\":\"${CLIENT_SECRET}\",\"Scopes\":[\"${SCOPE}\"]}")
  body=$(echo "$resp" | sed '$d')
  echo "$resp" | tail -n1
  API_TOKEN=$(echo "$body" | python3 -c 'import sys,json
try: print(json.load(sys.stdin)["ClientAuthenticationResult"]["AccessToken"])
except Exception: pass')
  if [ -n "$API_TOKEN" ]; then
    echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin)["ClientAuthenticationResult"]; d["AccessToken"]=d["AccessToken"][:20]+"..."; print(json.dumps(d))'
  else
    echo "$body"
  fi
  TOKEN="${API_TOKEN:-$CLI_TOKEN}"
fi

if [ -z "${TOKEN:-}" ]; then
  section "トークンが取れなかったので ALB 検証は中止"
  exit 1
fi

section "6. アクセストークンのクレーム"
decode_payload "$TOKEN"

section "7. 内部 ALB の JWT 検証"
call() {
  local label=$1; shift
  printf '%-28s ' "$label"
  curl -sk -m 10 -o /tmp/body -D /tmp/hdr -w 'HTTP %{http_code}' "$@" "https://${ALB}/${path}"
  printf '  body=%s' "$(head -c 80 /tmp/body)"
  wa=$(grep -i '^www-authenticate' /tmp/hdr | tr -d '\r')
  [ -n "$wa" ] && printf '  [%s]' "$wa"
  echo
}
path=ping;     call "/ping (認証なし)"
path=api/test; call "/api なし (401 期待)"
path=api/test; call "/api 正しいトークン (200 期待)" -H "Authorization: Bearer ${TOKEN}"
path=api/test; call "/api 偽トークン (401 期待)" -H "Authorization: Bearer xxx.yyy.zzz"
# 署名部分を壊したトークン
BAD="${TOKEN%.*}.AAAA"
path=api/test; call "/api 署名改ざん (401 期待)" -H "Authorization: Bearer ${BAD}"

if [ -n "${APIGW_JWKS_URL:-}" ]; then
  section "8. Private API Gateway の JWKS プロキシ (EC2 から VPCE 経由で取れるか)"
  echo "ALB に設定した jwks_endpoint: ${ALB_JWKS:-?}"
  for u in "$APIGW_JWKS_URL" ${APIGW_VPCE_JWKS_URL:+"$APIGW_VPCE_JWKS_URL"}; do
    echo "- $u"
    getent hosts "$(echo "$u" | sed -E 's#https://([^/]+)/.*#\1#')" || echo "resolve failed"
    curl -s -m 15 -o /tmp/body -w 'HTTP %{http_code}  ' "$u"
    python3 -c 'import json; d=json.load(open("/tmp/body")); print("keys:", [(k["kid"][:8]+"...", k["alg"]) for k in d["keys"]])' 2>/dev/null || head -c 200 /tmp/body
    echo
  done
fi
