#!/bin/bash
# 이미지 선택 이후 — 선택한 프로젝트(PROJECT_ID) 쿼터를 일괄 무제한(-1)으로 PUT (선택 사항)
# API: PUT ${DOMAIN}/identity/projects/${PROJECT_ID}/quota

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$(dirname "$SCRIPT_DIR")/common/env.sh"

# env 재로드 후, 사용자에게 무제한 쿼터 적용 여부를 묻고 y면 PUT 실행
prompt_apply_unlimited_quota_optional() {
  if [[ ! -f "$ENV_FILE" ]]; then
    echo "❌ env.sh 없음: $ENV_FILE"
    return 0
  fi
  source "$ENV_FILE"

  if [[ -z "${DOMAIN:-}" || -z "${PROJECT_ID:-}" || -z "${PROVIDER_ID:-}" ]]; then
    echo "⚠️ 쿼터 단계 건너뜀: DOMAIN/PROJECT_ID/PROVIDER_ID 중 일부가 비어 있습니다."
    return 0
  fi
  if [[ -z "${ACCESS_TOKEN:-}" && -z "${COOKIE_HEADER:-}" ]]; then
    echo "⚠️ 쿼터 단계 건너뜀: ACCESS_TOKEN 또는 COOKIE_HEADER가 필요합니다."
    return 0
  fi

  echo ""
  echo "┌────────────────────────────────────────────────────────────┐"
  echo "│ 선택한 프로젝트 쿼터: 전 항목 무제한(-1)으로 맞출까요?      │"
  echo "└────────────────────────────────────────────────────────────┘"
  echo "  프로젝트 ID: $PROJECT_ID"
  echo "  적용 시: compute / volume / network 쿼터가 모두 -1(무제한)으로 PUT 됩니다."
  echo ""
  echo "  y) 예 — 무제한 쿼터로 적용"
  echo "  n) 아니요 — 그대로 진행"
  echo ""
  local qchoice
  read -rp "선택 (y/n): " qchoice
  qchoice="${qchoice//$'\r'/}"
  qchoice="${qchoice//[[:space:]]/}"
  case "${qchoice,,}" in
    y|yes) ;;
    *)
      echo "→ 쿼터 변경 없이 진행합니다."
      return 0
      ;;
  esac

  local quota_url="${DOMAIN%/}/identity/projects/${PROJECT_ID}/quota"
  local payload='{"computeQuota":{"cores":-1,"instances":-1,"ram":-1,"keyPairs":-1,"metadataItems":-1},"volumeQuota":{"volumes":-1,"snapshots":-1,"backups":-1,"gigabytes":-1,"groups":-1,"backupGigabytes":-1},"networkQuota":{"floatingip":-1,"network":-1,"port":-1,"router":-1,"subnet":-1,"securityGroup":-1,"securityGroupRule":-1}}'

  local curl_opts=(
    -ks
    -H "Content-Type: application/json"
    -H "X-Project-Id: $PROJECT_ID"
    -H "X-Provider-Id: $PROVIDER_ID"
  )
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    curl_opts+=(-H "Authorization: Bearer $ACCESS_TOKEN")
  elif [[ -n "${COOKIE_HEADER:-}" ]]; then
    curl_opts+=(-H "Cookie: $COOKIE_HEADER")
  fi

  echo ""
  echo "[INFO] 프로젝트 쿼터 PUT 요청..."
  echo "   $quota_url"

  local resp http_code
  resp=$(curl "${curl_opts[@]}" -w "\n%{http_code}" -X PUT "$quota_url" -d "$payload" 2>&1)
  if echo "$resp" | grep -q "curl:"; then
    echo "❌ 쿼터 API 호출 실패: $resp"
    return 0
  fi

  http_code=$(echo "$resp" | tail -n1)
  resp=$(echo "$resp" | sed '$d')
  if [[ "$http_code" != "200" && "$http_code" != "201" && "$http_code" != "204" ]]; then
    echo "❌ 쿼터 적용 실패 (HTTP $http_code)"
    echo "$resp" | head -c 2000
    echo ""
    return 0
  fi

  echo "✅ 선택한 프로젝트 쿼터를 무제한(-1) 값으로 적용했습니다. (HTTP $http_code)"
  return 0
}
