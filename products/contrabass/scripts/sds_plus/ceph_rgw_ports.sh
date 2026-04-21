#!/bin/bash
# RGW 포트 조회(디버그). ceph_main.sh 가 CEPH_ROOT·CEPH_SCRIPT_DIR·ui 로드 후 source.

if [[ "${CEPH_RGW_PORTS_SH_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export CEPH_RGW_PORTS_SH_LOADED="true"

check_rgw_ports() {
  local SCRIPT_DIR="${CEPH_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

  print_header

  echo ""
  echo "📍 CEPH (SDS+) ｜ RGW 포트 조회 (디버그)"
  echo ""
  echo "ℹ️  환경 변수를 불러옵니다…"
  source "$CEPH_ROOT/config/env.sh"
  export DOMAIN="$CEPH_DOMAIN"

  if [[ "${CEPH_COMMON_LOADED:-}" != "true" ]]; then
    source "$SCRIPT_DIR/ceph_common.sh" 2>/dev/null || true
  fi

  if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
    export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
    export PROVIDER_ID="$SELECTED_PROVIDER_ID"
  else
    export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
  fi

  if [[ -z "$PROVIDER_ID" ]]; then
    echo "❌ CEPH_PROVIDER_ID(또는 PROVIDER_ID)가 설정되어 있지 않습니다."
    return 1
  fi

  echo "   Provider ID: $PROVIDER_ID"
  echo ""

  echo "ℹ️  토큰 발급 중…"
  if bash "$SCRIPT_DIR/ceph_token_refresh.sh" issue; then
    echo "✅ 토큰 발급에 성공했습니다."
    source "$CEPH_ROOT/config/env.sh"
    export DOMAIN="$CEPH_DOMAIN"
    if [[ -n "${SELECTED_PROVIDER_ID:-}" ]]; then
      export CEPH_PROVIDER_ID="$SELECTED_PROVIDER_ID"
      export PROVIDER_ID="$SELECTED_PROVIDER_ID"
    else
      export PROVIDER_ID="${CEPH_PROVIDER_ID:-}"
    fi
  else
    echo "❌ 토큰 발급에 실패했습니다."
    return 1
  fi

  ceph_http_prepare

  echo ""
  echo "────────────────────────────────────────"
  echo "1) RGW Gateway 목록"
  echo "────────────────────────────────────────"
  echo ""

  local gateway_list_resp
  if ! gateway_list_resp=$(safe_curl "RGW Gateway 목록" "${CURL_OPTS[@]}" -X GET "$DOMAIN/rgw/gateway/list?provider=$PROVIDER_ID" 2>/dev/null); then
    echo "❌ API 호출에 실패했습니다. (위 HTTP 오류 메시지 참고)"
  else
    echo "✅ Gateway 목록 API 호출 성공"
    echo ""
    echo "응답 (JSON):"
    echo "$gateway_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$gateway_list_resp"
    echo ""

    if echo "$gateway_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
      local data_count=$(echo "$gateway_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
      echo "   Gateway 개수: $data_count"
      echo ""

      if [[ $data_count -gt 0 ]]; then
        echo "포트 추출 시도…"
        for ((i=0; i<data_count; i++)); do
          echo ""
          echo "--- Gateway #$((i+1)) ---"
          local gateway_data=$(echo "$gateway_list_resp" | $JQ_CMD ".data[$i]" 2>/dev/null)
          echo "$gateway_data"
          echo ""

          echo "숫자 필드:"
          echo "$gateway_data" | $JQ_CMD -r 'to_entries[] | select(.value | type == "number") | "\(.key) = \(.value)"' 2>/dev/null
          echo ""

          local port=$(echo "$gateway_list_resp" | $JQ_CMD -r ".data[$i].port // .data[$i].frontendPort // .data[$i].rgwPort // .data[$i].portNumber // .data[$i].servicePort // .data[$i].frontend_config.port // .data[$i].frontend.port // .data[$i].rgw_frontend_port // .data[$i].rgwPortNumber // empty" 2>/dev/null)

          if [[ -z "$port" || "$port" == "null" || "$port" == "" ]]; then
            echo "필드 전체에서 포트 후보 검색…"
            local all_numbers=$(echo "$gateway_data" | $JQ_CMD -r '.. | numbers | select(. >= 8000 and . <= 9000)' 2>/dev/null)
            if [[ -n "$all_numbers" ]]; then
              echo "   🔍 8000–9000 범위 숫자:"
              echo "$all_numbers" | while read num; do
                echo "      → $num"
              done
              port=$(echo "$all_numbers" | head -1)
            fi
          fi

          if [[ -n "$port" && "$port" != "null" && "$port" != "" ]]; then
            echo "   ✅ 추정 포트: $port"
          else
            echo "   ⚠️  포트를 찾지 못했습니다."
          fi
        done
      fi
    fi
  fi

  echo ""
  echo "────────────────────────────────────────"
  echo "2) RGW 서비스 목록"
  echo "────────────────────────────────────────"
  echo ""

  local service_list_resp
  if ! service_list_resp=$(safe_curl "RGW 서비스 목록" "${CURL_OPTS[@]}" -X GET "$DOMAIN/cluster/service?provider=$PROVIDER_ID&serviceType=rgw" 2>/dev/null); then
    echo "❌ API 호출에 실패했습니다. (위 HTTP 오류 메시지 참고)"
  else
    echo "✅ 서비스 목록 API 호출 성공"
    echo ""
    echo "응답 (JSON):"
    echo "$service_list_resp" | $JQ_CMD '.' 2>/dev/null || echo "$service_list_resp"
    echo ""

    if echo "$service_list_resp" | $JQ_CMD -e '.data' >/dev/null 2>&1; then
      local service_count=$(echo "$service_list_resp" | $JQ_CMD '.data | length' 2>/dev/null)
      echo "   서비스 개수: $service_count"
      echo ""

      if [[ $service_count -gt 0 ]]; then
        echo "포트 추출 시도…"
        for ((i=0; i<service_count; i++)); do
          echo ""
          echo "--- Service #$((i+1)) ---"
          local service_data=$(echo "$service_list_resp" | $JQ_CMD ".data[$i]" 2>/dev/null)
          echo "$service_data"
          echo ""

          echo "숫자 필드:"
          echo "$service_data" | $JQ_CMD -r 'to_entries[] | select(.value | type == "number") | "\(.key) = \(.value)"' 2>/dev/null
          echo ""

          local port=$(echo "$service_list_resp" | $JQ_CMD -r ".data[$i].port // .data[$i].spec.port // .data[$i].serviceSpec.port // .data[$i].rgwPort // .data[$i].frontendPort // empty" 2>/dev/null)

          if [[ -z "$port" || "$port" == "null" || "$port" == "" ]]; then
            echo "필드 전체에서 포트 후보 검색…"
            local all_numbers=$(echo "$service_data" | $JQ_CMD -r '.. | numbers | select(. >= 8000 and . <= 9000)' 2>/dev/null)
            if [[ -n "$all_numbers" ]]; then
              echo "   🔍 8000–9000 범위 숫자:"
              echo "$all_numbers" | while read num; do
                echo "      → $num"
              done
              port=$(echo "$all_numbers" | head -1)
            fi
          fi

          if [[ -n "$port" && "$port" != "null" && "$port" != "" ]]; then
            echo "   ✅ 추정 포트: $port"
          else
            echo "   ⚠️  포트를 찾지 못했습니다."
          fi
        done
      fi
    fi
  fi

  echo ""
  echo "────────────────────────────────────────"
  echo "포트 조회를 마쳤습니다."
  echo "────────────────────────────────────────"
}
