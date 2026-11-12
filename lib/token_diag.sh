#!/bin/bash
# 첫 토큰 발급 실패 진단 — 원인 분류·네트워크 점검 결과를 화면에 출력 (lib/token.sh에서 로드)
# 화면에는 요약만, 경로·ARP·임시 조치 등 상세는 TOKEN_LOG_FILE에만 기록
# 화면 양식은 환경 설정 입력 화면(구분선·"✅ 완료된 항목:"·"   ✓ 이름 : 값")에 맞춤

# 진단 상세를 토큰 로그 파일에만 기록
_tdiag_log() {
  local log_file="${TOKEN_LOG_FILE:-}"
  [[ -z "$log_file" || "$log_file" == "/dev/null" ]] && return 0
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] [진단] $1" >> "$log_file" 2>/dev/null || true
}

# 얇은 구분선 (ui.sh가 없으면 같은 모양으로 직접 출력)
_tdiag_divider() {
  if declare -f ui_divider >/dev/null 2>&1; then
    ui_divider thin
  else
    printf '%*s\n' "${UI_DIVIDER_WIDTH:-120}" '' | tr ' ' '-'
  fi
}

# 제목 블록: 구분선 / ❌ 토큰 발급 실패: 원인 / 구분선
_tdiag_title() {
  echo ""
  _tdiag_divider
  echo -e "${RED:-}❌ 토큰 발급 실패: $1${NC:-}"
  _tdiag_divider
}

# 점검 결과 줄 출력 + 로그 기록 ($1=표시 폭 12로 맞춘 라벨, $2=값). 첫 줄 앞에 "📋 점검 결과:"
_tdiag_line() {
  local label="$1"
  if [[ "${_TD_LINE_STARTED:-}" != "1" ]]; then
    echo ""
    echo "📋 점검 결과:"
    _TD_LINE_STARTED=1
  fi
  printf '   • %s: %s%s%s\n' "$label" "${PURPLE:-}" "$2" "${NC:-}"
  label="${label%"${label##*[! ]}"}"
  _tdiag_log "${label}: $2"
}

# 확인할 사항 줄 출력 + 로그 기록. 첫 줄 앞에 "💡 확인할 사항:"
_tdiag_hint() {
  if [[ "${_TD_HINT_STARTED:-}" != "1" ]]; then
    echo ""
    echo "💡 확인할 사항:"
    _TD_HINT_STARTED=1
  fi
  echo "   • $1"
  _tdiag_log "안내: $1"
}

_tdiag_is_ipv4() {
  local re='^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
  [[ $1 =~ $re ]]
}

# /etc/hosts에서 host가 등록된 줄 최대 3줄 (주석 줄 제외, 원문 그대로)
_tdiag_hosts_lines() {
  local host="$1"
  [[ -r /etc/hosts ]] || return 0
  awk -v h="$host" '
    /^[ \t]*#/ { next }
    {
      s = $0
      sub(/^[ \t]+/, "", s)
      sub(/[ \t]*#.*$/, "", s)
      n = split(s, f, /[ \t]+/)
      for (i = 2; i <= n; i++) if (f[i] == h) { print $0; break }
    }' /etc/hosts | head -3
}

# 시스템 리졸버로 IPv4 조회 (Linux getent, macOS dscacheutil)
_tdiag_resolve_ipv4() {
  local host="$1"
  if command -v getent >/dev/null 2>&1; then
    getent ahostsv4 "$host" 2>/dev/null | awk '{print $1; exit}'
  elif command -v dscacheutil >/dev/null 2>&1; then
    dscacheutil -q host -a name "$host" 2>/dev/null | awk '/^ip_address:/{print $2; exit}'
  fi
}

# 3초 안에 TCP 연결되면 성공 (bash /dev/tcp, timeout 없으면 백그라운드 종료 방식)
# 실패 오류가 "Connection refused"면 _TD_TCP_REFUSED=1 (한글 로케일 문구를 피하려고 LC_ALL=C)
_tdiag_tcp_open() {
  local ip="$1" port="$2" err rc
  _TD_TCP_REFUSED=0
  if command -v timeout >/dev/null 2>&1; then
    err=$(LC_ALL=C timeout 3 bash -c "exec 3<>/dev/tcp/$ip/$port" 2>&1 >/dev/null)
    rc=$?
  else
    # 바깥 서브셸 stderr를 버려 bash 3.2의 "Terminated" 작업 알림이 화면에 나오지 않게 함
    err=$(
      (
        LC_ALL=C bash -c "exec 3<>/dev/tcp/$ip/$port" 2>&1 &
        pid=$!
        ( sleep 3; kill "$pid" ) >/dev/null 2>&1 &
        killer=$!
        wait "$pid"
        rc=$?
        kill "$killer" 2>/dev/null
        exit $rc
      ) 2>/dev/null
    )
    rc=$?
  fi
  [[ $rc -ne 0 && "$err" == *"Connection refused"* ]] && _TD_TCP_REFUSED=1
  return $rc
}

# 나가는 인터페이스·게이트웨이 → _TD_DEV, _TD_GW (직접 연결이면 _TD_GW 비움)
_tdiag_route() {
  local ip="$1" out
  _TD_DEV=""
  _TD_GW=""
  if command -v ip >/dev/null 2>&1; then
    out=$(ip route get "$ip" 2>/dev/null | head -1)
    _TD_DEV=$(echo "$out" | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i+1); exit}}')
    _TD_GW=$(echo "$out" | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i+1); exit}}')
  elif command -v route >/dev/null 2>&1; then
    out=$(route -n get "$ip" 2>/dev/null)
    _TD_DEV=$(echo "$out" | awk '/interface:/{print $2; exit}')
    _TD_GW=$(echo "$out" | awk '/gateway:/{print $2; exit}')
  fi
}

# ARP를 쓰는 이더넷 계열 인터페이스인지 (VPN 터널·루프백 제외)
_tdiag_iface_has_arp() {
  local dev="$1"
  if [[ -r "/sys/class/net/$dev/type" ]]; then
    [[ "$(cat "/sys/class/net/$dev/type" 2>/dev/null)" == "1" ]]
    return
  fi
  command -v ifconfig >/dev/null 2>&1 && ifconfig "$dev" 2>/dev/null | grep -q 'ether '
}

# ARP 테이블의 MAC → _TD_MAC (없으면 비움), 원문 → _TD_NEIGH_RAW
_tdiag_neigh() {
  local ip="$1" dev="$2"
  _TD_MAC=""
  _TD_NEIGH_RAW=""
  if command -v ip >/dev/null 2>&1; then
    _TD_NEIGH_RAW=$(ip neigh show "$ip" dev "$dev" 2>/dev/null | head -1)
    _TD_MAC=$(echo "$_TD_NEIGH_RAW" | awk '{for (i = 1; i < NF; i++) if ($i == "lladdr") {print $(i+1); exit}}')
  elif command -v arp >/dev/null 2>&1; then
    _TD_NEIGH_RAW=$(arp -n "$ip" 2>/dev/null | head -1)
    _TD_MAC=$(echo "$_TD_NEIGH_RAW" | awk '{for (i = 1; i < NF; i++) if ($i == "at" && $(i+1) ~ /:/) {print $(i+1); exit}}')
  fi
}

# 설정된 HTTPS 프록시 (계정 정보는 가림)
_tdiag_proxy() {
  local p="${HTTPS_PROXY:-${https_proxy:-${ALL_PROXY:-${all_proxy:-}}}}"
  [[ -n "$p" ]] && echo "$p" | sed -E 's#//[^/@]*@#//***@#'
}

_tdiag_print_log_hint() {
  local f="${TOKEN_LOG_FILE:-}"
  [[ -n "$f" && "$f" != "/dev/null" ]] || return 0
  echo ""
  echo "ℹ️  상세 로그: $f"
}

# 서버가 응답한 경우 (HTTP 코드 기준)
_tdiag_report_http() {
  local url="$1" http="$2" msg="$3" user_status="$4"
  local title
  local portal_hint="포털에 같은 계정으로 로그인해 계정 상태(비밀번호 만료·잠금·MFA 추가 인증 등)를 확인하세요."
  case "$http" in
    401|403) title="계정 정보 오류 (HTTP $http)" ;;
    # 경로가 틀리면 BootFactory 앞단 nginx가 404 대신 405를 줌 (예: DOMAIN에 브라우저 화면 경로가 붙은 경우)
    404|405) title="요청 주소를 찾을 수 없음 (HTTP $http)" ;;
    # BootFactory는 없는 계정에도 500 + message("User not found.")를 주므로 메시지가 있으면 장애로 단정하지 않음
    5[0-9][0-9])
      if [[ -n "$msg" ]]; then title="서버가 요청을 거부함 (HTTP $http)"; else title="서버 오류 (HTTP $http)"; fi ;;
    200|201) title="응답에 토큰이 없음 (HTTP $http)" ;;
    *) title="서버가 요청을 거부함 (HTTP $http)" ;;
  esac
  _tdiag_title "$title"
  _tdiag_log "$title / POST $url"
  [[ "$http" == "404" || "$http" == "405" ]] && _tdiag_line "요청 주소   " "$url"
  [[ -n "$msg" ]] && _tdiag_line "서버 메시지 " "$msg"
  [[ -n "$user_status" ]] && _tdiag_line "계정 상태   " "$user_status"
  case "$http" in
    # 400: USER_ID·비밀번호 빈 값 ("입력 필드가 올바르지 않습니다.")
    400|401|403)
      _tdiag_hint "환경 설정에서 USER_ID와 비밀번호 값을 확인하세요."
      ;;
    404|405)
      _tdiag_hint "환경 설정에서 DOMAIN 값을 확인하세요."
      ;;
    5[0-9][0-9])
      if [[ -n "$msg" ]]; then
        _tdiag_hint "계정 관련 메시지면 환경 설정에서 USER_ID와 비밀번호 값을 확인하세요."
      else
        # 포털 로그인도 같은 BootFactory를 거치므로 서버 정상 여부를 사용자가 바로 확인할 수 있는 방법
        _tdiag_hint "웹 포털에 로그인되는지 확인하세요."
      fi
      ;;
    200|201)
      _tdiag_hint "$portal_hint"
      ;;
    *)
      if [[ -n "$user_status" ]]; then
        _tdiag_hint "$portal_hint"
      elif [[ -n "$msg" ]]; then
        _tdiag_hint "위 서버 메시지를 확인하세요."
      else
        # 메시지가 없으면 응답 본문 앞부분이 토큰 로그에 남음 (_bootfactory_record_failure)
        _tdiag_hint "상세 로그에서 서버 응답을 확인하세요."
      fi
      ;;
  esac
}

# 서버 응답을 받지 못한 경우 (curl 종료 코드 기준) — 이름 해석·포트·MAC 점검 후 출력
_tdiag_report_network() {
  local url="$1" curl_rc="$2" curl_err="$3" http="${4:-000}"
  local rest="${url#*://}" hostport host port title text
  hostport="${rest%%/*}"
  host="${hostport%%:*}"
  port="${hostport##*:}"
  if [[ "$port" == "$hostport" ]]; then
    port=443
    [[ "$url" == http://* ]] && port=80
  fi

  # 1) 이름 해석: /etc/hosts 줄 → 없으면 DNS
  local ip="" hosts_out="" dns_tried=0
  if _tdiag_is_ipv4 "$host"; then
    ip="$host"
  else
    hosts_out=$(_tdiag_hosts_lines "$host")
    [[ -n "$hosts_out" ]] && ip=$(echo "$hosts_out" | head -1 | awk '{print $1}')
    if [[ -z "$ip" ]]; then
      dns_tried=1
      ip=$(_tdiag_resolve_ipv4 "$host")
    fi
  fi
  local resolved=1
  [[ "$curl_rc" == "6" || -z "$ip" ]] && resolved=0

  # 2) 포트 → 경로 → MAC (포트 점검이 ARP 항목을 갱신하므로 이 순서)
  local port_ok=0 direct=0
  if [[ $resolved -eq 1 ]]; then
    _tdiag_tcp_open "$ip" "$port" && port_ok=1
    _tdiag_route "$ip"
    if [[ -n "$_TD_DEV" && -z "$_TD_GW" ]] && _tdiag_iface_has_arp "$_TD_DEV"; then
      direct=1
      _tdiag_neigh "$ip" "$_TD_DEV"
    fi
  fi

  # 3) 제목 — 28은 포트가 연결됐으면 응답 대기 시간 초과(--max-time·TLS 단계), 아니면 연결 시간 초과
  #    괄호에는 로그와 같은 코드 표기 (HTTP 000, curl N)
  case "$curl_rc" in
    6) title="서버 주소를 찾을 수 없음" ;;
    7) title="서버에 연결할 수 없음" ;;
    28)
      if [[ $port_ok -eq 1 ]]; then title="서버 응답 시간 초과"; else title="서버 연결 시간 초과"; fi ;;
    35|52|56) title="서버와 통신 중 연결이 끊김" ;;
    *) title="서버 요청 실패" ;;
  esac
  title="$title (HTTP ${http:-000}, curl $curl_rc)"
  _tdiag_title "$title"
  _tdiag_log "$title / ${curl_err} / POST $url"

  # 4) 점검 결과
  _tdiag_line "대상        " "$host"
  if ! _tdiag_is_ipv4 "$host"; then
    if [[ -z "$hosts_out" ]]; then
      _tdiag_line "/etc/hosts  " "등록된 줄 없음"
    else
      while read -r text; do
        _tdiag_line "/etc/hosts  " "$(echo "$text" | tr -s ' \t' ' ')"
      done <<< "$hosts_out"
    fi
    [[ $dns_tried -eq 1 ]] && _tdiag_line "DNS 조회    " "${ip:-실패}"
  fi
  local proxy
  proxy=$(_tdiag_proxy)
  [[ -n "$proxy" ]] && _tdiag_line "프록시      " "$proxy"

  # 조치 후 연결 확인 명령 — 실패한 요청의 scheme://호스트[:포트]
  local check_cmd="curl -ksSI ${url%%://*}://${hostport}"

  if [[ $resolved -eq 0 ]]; then
    _tdiag_hint "VPN 연결 또는 /etc/hosts 등록을 확인하세요."
    echo "     예) <서버 IP>  $host"
    _tdiag_hint "조치 후 연결 확인: $check_cmd"
    return 0
  fi

  if [[ $port_ok -eq 1 ]]; then
    _tdiag_line "포트 연결   " "$ip:$port 연결됨"
  elif [[ $_TD_TCP_REFUSED -eq 1 ]]; then
    _tdiag_line "포트 연결   " "$ip:$port 연결 거부"
  else
    _tdiag_line "포트 연결   " "$ip:$port 응답 없음"
  fi
  _tdiag_log "경로: dev ${_TD_DEV:-확인 불가}${_TD_GW:+, 게이트웨이 $_TD_GW 경유}"
  if [[ $direct -eq 1 ]]; then
    _tdiag_log "ARP: ${_TD_NEIGH_RAW:-항목 없음}"
    _tdiag_line "MAC 주소    " "${_TD_MAC:-응답 없음} ($_TD_DEV)"
  fi

  # 5) 확인할 사항 (원인별 할 일 → 조치 후 연결 확인 명령). 사실은 위 점검 결과에 있으므로 할 일만 안내
  if [[ $port_ok -eq 1 ]]; then
    _tdiag_hint "웹 포털에 로그인되는지, 중간의 프록시·보안 장비 설정을 확인하세요."
  elif [[ $_TD_TCP_REFUSED -eq 1 ]]; then
    # 거부 = 그 IP를 가진 장비까지 도달함 → VPN·MAC 문제가 아님 (MAC이 틀리면 보통 응답 없음)
    _tdiag_hint "포트 번호와 서비스 실행 여부, 방화벽 설정을 확인하세요."
  elif [[ $direct -eq 1 && -z "$_TD_MAC" ]]; then
    _tdiag_hint "IP가 맞는지, 서버(VIP)가 켜져 있는지 확인하세요."
  else
    # 현장에서는 VPN 없이 deploy 서버 안에서 실행하는 경우가 많아 조건부로 안내
    [[ $direct -eq 0 ]] && _tdiag_hint "VPN을 쓰는 환경이면 VPN 연결을 확인하세요."
    _tdiag_hint "방화벽에서 ${ip}:${port} 접속이 허용되어 있는지 확인하세요."
    if [[ $direct -eq 1 ]]; then
      _tdiag_hint "위 MAC 주소가 VIP를 가진 VM의 MAC과 같은지 확인하세요."
      command -v ip >/dev/null 2>&1 && _tdiag_log "임시 조치(MAC이 다를 때): sudo ip neigh replace $ip lladdr <VIP VM의 MAC> nud permanent dev $_TD_DEV (재부팅 전까지 유지, VIP가 다른 VM으로 옮겨지면 다시 끊길 수 있음)"
    fi
  fi
  _tdiag_hint "조치 후 연결 확인: $check_cmd"
  return 0
}

# 데몬 기동 실패 직후 호출 — 마지막 실패 정보 파일을 읽어 진단 출력 후 삭제
token_diag_report() {
  local err_file url="" curl_rc="" curl_err="" http="" msg="" user_status="" k v
  err_file=$(_token_last_error_file 2>/dev/null) || err_file=""
  if [[ -n "$err_file" && -f "$err_file" ]]; then
    while IFS='=' read -r k v; do
      case "$k" in
        URL) url="$v" ;;
        CURL_RC) curl_rc="$v" ;;
        CURL_ERR) curl_err="$v" ;;
        HTTP_CODE) http="$v" ;;
        MESSAGE) msg="$v" ;;
        USER_STATUS) user_status="$v" ;;
      esac
    done < "$err_file"
    rm -f "$err_file" 2>/dev/null || true
  fi

  _TD_LINE_STARTED=""
  _TD_HINT_STARTED=""
  if [[ -z "$url" ]]; then
    # 발급 요청을 보내지 못함 — DOMAIN이 없어 요청 주소를 만들지 못했거나, 비밀번호 입력을 건너뛴 경우
    _tdiag_title "발급 요청을 보내지 못함"
    _tdiag_hint "환경 설정에서 DOMAIN·USER_ID·비밀번호 값이 입력되어 있는지 확인하세요."
  elif [[ "$curl_rc" == "0" ]]; then
    _tdiag_report_http "$url" "$http" "$msg" "$user_status"
  else
    _tdiag_report_network "$url" "$curl_rc" "$curl_err" "$http"
  fi
  _tdiag_print_log_hint
}
