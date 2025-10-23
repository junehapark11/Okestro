#!/bin/bash
# cb_token_refresh.sh — Contrabass 3.0.4 토큰 갱신 스크립트
# 사용법: bash cb_token_refresh.sh

set +e  # 오류나도 종료하지 않음
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/env.sh"

echo "──────────────────────────────────────────────"
echo "🔁 [INFO] Token refresh process started"
echo "🔍 [INFO] Script dir: $SCRIPT_DIR"
echo "🔍 [INFO] ENV file:   $ENV_FILE"
echo "──────────────────────────────────────────────"

# ───────────────────────────────────────────────
# 1. env.sh 존재 여부 확인
# ───────────────────────────────────────────────
if [[ ! -f "$ENV_FILE" ]]; then
  echo "❌ [ERROR] env.sh 파일이 존재하지 않습니다."
  echo "   (${ENV_FILE})"
  exit 0
fi

# ───────────────────────────────────────────────
# 2. env.sh 로드 (DOMAIN, REFRESH_TOKEN)
# ───────────────────────────────────────────────
source "$ENV_FILE"

if [[ -z "${DOMAIN:-}" || -z "${REFRESH_TOKEN:-}" ]]; then
  echo "❌ [ERROR] DOMAIN 또는 REFRESH_TOKEN 값이 없습니다."
  echo "   env.sh를 확인하세요."
  exit 0
fi

# Contrabass admin → bootfactory 도메인 변환
BOOT_BASE="${DOMAIN%/contrabass/admin}/bootfactory"

# ───────────────────────────────────────────────
# 3. API 호출 (/token/extend)
# ───────────────────────────────────────────────
echo "🔐 [INFO] Refreshing tokens via:"
echo "     POST ${BOOT_BASE}/api/token/extend"

HTTP_RES=$(curl -skL -w "\n%{http_code}" \
  -X POST "${BOOT_BASE}/api/token/extend" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${REFRESH_TOKEN}" \
  -d "{}")

HTTP_CODE=$(echo "$HTTP_RES" | tail -n1)
RESPONSE=$(echo "$HTTP_RES" | sed '$d')

echo "──────────────────────────────────────────────"
echo "HTTP_CODE: $HTTP_CODE"
echo "──────────────────────────────────────────────"

if [[ "$HTTP_CODE" != "200" ]]; then
  echo "❌ [ERROR] 토큰 갱신 실패 (code=$HTTP_CODE)"
  echo "$RESPONSE" | head -30
  exit 1
fi

# ───────────────────────────────────────────────
# 4. 응답에서 토큰 추출
# ───────────────────────────────────────────────
ACCESS_TOKEN=$(echo "$RESPONSE" | jq -r '.data.accessToken // empty')
REFRESH_TOKEN_NEW=$(echo "$RESPONSE" | jq -r '.data.refreshToken // empty')

if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "null" ]]; then
  echo "❌ [ERROR] ACCESS_TOKEN 추출 실패. 응답:"
  echo "$RESPONSE" | head -50
  exit 1
fi

# ───────────────────────────────────────────────
# 5. env.sh 갱신
# ───────────────────────────────────────────────
# ACCESS_TOKEN 업데이트 - 임시 파일 사용으로 안전하게 처리
awk -v token="$ACCESS_TOKEN" '
  /^export ACCESS_TOKEN=/ { print "export ACCESS_TOKEN=\"" token "\""; next }
  { print }
' "$ENV_FILE" > "$ENV_FILE.tmp" && mv "$ENV_FILE.tmp" "$ENV_FILE"

if grep -q '^export REFRESH_TOKEN=' "$ENV_FILE"; then
  # REFRESH_TOKEN 업데이트 - 임시 파일 사용으로 안전하게 처리
  awk -v token="$REFRESH_TOKEN_NEW" '
    /^export REFRESH_TOKEN=/ { print "export REFRESH_TOKEN=\"" token "\""; next }
    { print }
  ' "$ENV_FILE" > "$ENV_FILE.tmp" && mv "$ENV_FILE.tmp" "$ENV_FILE"
else
  echo "export REFRESH_TOKEN=\"$REFRESH_TOKEN_NEW\"" >> "$ENV_FILE"
fi

# ───────────────────────────────────────────────
# 6. 결과 출력
# ───────────────────────────────────────────────
echo "✅ [SUCCESS] Tokens refreshed successfully"
echo "   ACCESS_TOKEN  → ${#ACCESS_TOKEN} chars"
echo "   REFRESH_TOKEN → ${#REFRESH_TOKEN_NEW} chars"
echo "──────────────────────────────────────────────"
echo "🎯 [INFO] Script finished without forced exit"
echo "──────────────────────────────────────────────"
