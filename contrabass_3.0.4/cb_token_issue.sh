#!/bin/bash
# cb_token_issue.sh — Contrabass 3.0.4 최초 토큰 발급 스크립트 (안정모드)
# 오류 발생해도 bash 전체 종료되지 않음

set +e  # ❗ strict mode 해제 — 오류 발생해도 exit하지 않음
set -u  # 존재하지 않는 변수를 쓰면 경고는 띄우되 종료는 안 함

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/env.sh"

echo "──────────────────────────────────────────────"
echo "🔍 [INFO] Script dir: $SCRIPT_DIR"
echo "🔍 [INFO] ENV file:   $ENV_FILE"
echo "──────────────────────────────────────────────"

# ───────────────────────────────────────────────
# 계정 정보
# ───────────────────────────────────────────────
USER_ID="hh.heo"
PASSWORD_BASE64="NTIxODUyMTk0NDg4MDg4M16tIfRsyG0Ij1z/tkWzAQM="
DOMAIN="https://devsim.console.bf.okestro.cloud/v1/contrabass/admin"

# ───────────────────────────────────────────────
# env.sh 확인
# ───────────────────────────────────────────────
if [[ ! -f "$ENV_FILE" ]]; then
  echo "⚠️  [WARN] env.sh 파일이 없습니다. (${ENV_FILE})"
  echo "   진행은 계속되지만 토큰은 반영되지 않습니다."
else
  echo "✅ [INFO] env.sh 확인됨."
fi

# ───────────────────────────────────────────────
# API 경로 계산
# ───────────────────────────────────────────────
V1_BASE="${DOMAIN%/contrabass/admin}"
BOOT_BASE="${V1_BASE}/bootfactory"

echo "🔐 [INFO] Requesting initial token..."
echo "    POST ${BOOT_BASE}/api/token/issue"

# ───────────────────────────────────────────────
# API 요청
# ───────────────────────────────────────────────
HTTP_RES=$(curl -skL -w "\n%{http_code}" \
  -X POST "${BOOT_BASE}/api/token/issue" \
  -H "Content-Type: application/json" \
  -d "{\"userId\": \"$USER_ID\", \"password\": \"$PASSWORD_BASE64\"}")

HTTP_CODE=$(echo "$HTTP_RES" | tail -n1)
RESPONSE=$(echo "$HTTP_RES" | sed '$d')

echo "──────────────────────────────────────────────"
echo "HTTP_CODE: $HTTP_CODE"
echo "──────────────────────────────────────────────"

# ───────────────────────────────────────────────
# 응답 검증
# ───────────────────────────────────────────────
if [[ "$HTTP_CODE" != "200" ]]; then
  echo "❌ [ERROR] HTTP 요청 실패 (code=$HTTP_CODE)"
  echo "Response body:"
  echo "$RESPONSE" | head -50
  echo "⚠️  계속 진행하지만 토큰은 갱신되지 않습니다."
else
  ACCESS_TOKEN=$(echo "$RESPONSE" | jq -r '.data.accessToken // empty')
  REFRESH_TOKEN=$(echo "$RESPONSE" | jq -r '.data.refreshToken // empty')

  if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "null" ]]; then
    echo "❌ [ERROR] ACCESS_TOKEN이 비어 있음. 응답:"
    echo "$RESPONSE" | head -50
  else
    if [[ -f "$ENV_FILE" ]]; then
      # ACCESS_TOKEN 업데이트 - 임시 파일 사용으로 안전하게 처리
      awk -v token="$ACCESS_TOKEN" '
        /^export ACCESS_TOKEN=/ { print "export ACCESS_TOKEN=\"" token "\""; next }
        { print }
      ' "$ENV_FILE" > "$ENV_FILE.tmp" && mv "$ENV_FILE.tmp" "$ENV_FILE"

      if grep -q '^export REFRESH_TOKEN=' "$ENV_FILE"; then
        # REFRESH_TOKEN 업데이트 - 임시 파일 사용으로 안전하게 처리
        awk -v token="$REFRESH_TOKEN" '
          /^export REFRESH_TOKEN=/ { print "export REFRESH_TOKEN=\"" token "\""; next }
          { print }
        ' "$ENV_FILE" > "$ENV_FILE.tmp" && mv "$ENV_FILE.tmp" "$ENV_FILE"
      else
        echo "export REFRESH_TOKEN=\"$REFRESH_TOKEN\"" >> "$ENV_FILE"
      fi

      echo "✅ [SUCCESS] Tokens saved to env.sh"
      echo "   ACCESS_TOKEN  → ${#ACCESS_TOKEN} chars"
      echo "   REFRESH_TOKEN → ${#REFRESH_TOKEN} chars"
    else
      echo "⚠️  [WARN] env.sh 없음 → 토큰은 갱신되지 않음"
    fi
  fi
fi

echo "──────────────────────────────────────────────"
echo "🎯 [INFO] Script finished without forced exit"
echo "──────────────────────────────────────────────"

# ✔️ 최종 메시지 출력
if [[ "$HTTP_CODE" == "200" && -n "$ACCESS_TOKEN" && "$ACCESS_TOKEN" != "null" ]]; then
  echo ""
  echo "✅ 토큰 발급이 완료되었습니다."
else
  echo ""
  echo "⚠️  토큰 발급에 실패했거나 일부 정보가 누락되었습니다."
fi

# 🖐 사용자 입력 대기
clear
exit 0
