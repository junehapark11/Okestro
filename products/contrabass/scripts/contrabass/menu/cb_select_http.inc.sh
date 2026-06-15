# 리소스 선택 API curl·HTTP 응답 검사 (source 전용)
# 실패 시 Enter 후 return 3 → 환경 설정 메뉴

# 중복 source 방지·함수 1회 정의
if [[ "${CB_SELECT_HTTP_INC_LOADED:-}" != "true" ]]; then
  export CB_SELECT_HTTP_INC_LOADED="true"

  # $1=응답 변수명, $2=jq. curl/비2xx 실패 3, 200/201 성공 0
  _cb_select_check_api_response() {
    local _resp_var="$1"
    local jq_cmd="${2:-jq}"
    local _resp_body="${!1}"
    local http_code _stripped _cerr

    # curl transport 오류
    if echo "$_resp_body" | grep -q "curl:"; then
      echo ""
      echo "❌ API 호출에 실패했습니다."
      _cerr="$_resp_body"
      [[ ${#_cerr} -gt 400 ]] && _cerr="${_cerr:0:400}..."
      echo "   ${_cerr}"
      echo ""
      read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
      return 3
    fi

    # 본문·HTTP 코드 분리 (curl -w "\n%{http_code}" 형식)
    http_code=$(echo "$_resp_body" | tail -n1)
    if ! [[ "$http_code" =~ ^[0-9]{3}$ ]]; then
      return 0
    fi
    _stripped=$(echo "$_resp_body" | sed '$d')
    printf -v "$_resp_var" '%s' "$_stripped"

    if [[ "$http_code" == "200" || "$http_code" == "201" ]]; then
      return 0
    fi

    # 401/403/기타 HTTP 오류 안내
    echo ""
    if [[ "$http_code" == "401" ]]; then
      echo "❌ 인증에 실패했습니다. (HTTP 401)"
    elif [[ "$http_code" == "403" ]]; then
      echo "❌ 접근이 거부되었습니다. (HTTP 403)"
    else
      echo "❌ API 응답 오류 (HTTP $http_code)"
      echo "   참고용 응답 일부:"
      echo "$_stripped" | $jq_cmd '.' 2>/dev/null | head -12 || echo "$_stripped" | head -8
    fi
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  }
fi
