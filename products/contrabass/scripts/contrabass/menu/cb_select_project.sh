#!/bin/bash
# GET …/provider/projects 트리 조회·선택
# → PROJECT_ID (PROVIDER_ID 선행, source 후 select_contrabass_project)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_ROOT="${CB_ROOT:-${PROJECT_ROOT:-$(dirname "$(dirname "$(dirname "$SCRIPT_DIR")")")}}"
ENV_FILE="${CB_CONFIG_DIR:-$_ROOT/config}/env.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/cb_select_http.inc.sh"

_cb_project_quota_normalize() {
  local response="$1"
  echo "$response" | $JQ_CMD -c '
    def limit: if type == "object" then (.limit // null) else . end;
    .data as $data |
    {
      compute: {
        cores: ($data.compute.cores // $data.computeQuota.cores // null),
        instances: ($data.compute.instances // $data.computeQuota.instances // null),
        ram: ($data.compute.ram // $data.computeQuota.ram // null),
        key_pairs: ($data.compute.keyPairs // $data.compute.key_pairs // $data.computeQuota.keyPairs // $data.computeQuota.key_pairs // null),
        metadata_items: ($data.compute.metadataItems // $data.compute.metadata_items // $data.computeQuota.metadataItems // $data.computeQuota.metadata_items // null),
        server_groups: ($data.compute.serverGroups // $data.compute.server_groups // $data.computeQuota.serverGroups // $data.computeQuota.server_groups // null),
        server_group_members: ($data.compute.serverGroupMembers // $data.compute.server_group_members // $data.computeQuota.serverGroupMembers // $data.computeQuota.server_group_members // null),
        fixed_ips: ($data.compute.fixedIps // $data.compute.fixed_ips // $data.computeQuota.fixedIps // $data.computeQuota.fixed_ips // null),
        floating_ips: ($data.compute.floatingIps // $data.compute.floating_ips // $data.computeQuota.floatingIps // $data.computeQuota.floating_ips // null),
        security_groups: ($data.compute.securityGroups // $data.compute.security_groups // $data.computeQuota.securityGroups // $data.computeQuota.security_groups // null),
        security_group_rules: ($data.compute.securityGroupRules // $data.compute.security_group_rules // $data.computeQuota.securityGroupRules // $data.computeQuota.security_group_rules // null),
        injected_files: ($data.compute.injectedFiles // $data.compute.injected_files // $data.computeQuota.injectedFiles // $data.computeQuota.injected_files // null),
        injected_file_path_bytes: ($data.compute.injectedFilePathBytes // $data.compute.injected_file_path_bytes // $data.computeQuota.injectedFilePathBytes // $data.computeQuota.injected_file_path_bytes // null),
        injected_file_content_bytes: ($data.compute.injectedFileContentBytes // $data.compute.injected_file_content_bytes // $data.computeQuota.injectedFileContentBytes // $data.computeQuota.injected_file_content_bytes // null)
      },
      volume: {
        volumes: ($data.volume.volumes // $data.volumeQuota.volumes // null),
        snapshots: ($data.volume.snapshots // $data.volumeQuota.snapshots // null),
        backups: ($data.volume.backups // $data.volumeQuota.backups // null),
        groups: ($data.volume.groups // $data.volumeQuota.groups // null),
        gigabytes: ($data.volume.gigabytes // $data.volumeQuota.gigabytes // null),
        backup_gigabytes: ($data.volume.backupGigabytes // $data.volume.backup_gigabytes // $data.volumeQuota.backupGigabytes // $data.volumeQuota.backup_gigabytes // null)
      },
      network: {
        floatingip: (($data.network.floatingip // $data.networkQuota.floatingip // null) | limit),
        network: (($data.network.network // $data.networkQuota.network // null) | limit),
        port: (($data.network.port // $data.networkQuota.port // null) | limit),
        router: (($data.network.router // $data.networkQuota.router // null) | limit),
        subnet: (($data.network.subnet // $data.networkQuota.subnet // null) | limit),
        subnetpool: (($data.network.subnetpool // $data.networkQuota.subnetpool // null) | limit),
        rbac_policy: (($data.network.rbacPolicy // $data.network.rbac_policy // $data.networkQuota.rbacPolicy // $data.networkQuota.rbac_policy // null) | limit),
        security_group: (($data.network.securityGroup // $data.network.security_group // $data.networkQuota.securityGroup // $data.networkQuota.security_group // null) | limit),
        security_group_rule: (($data.network.securityGroupRule // $data.network.security_group_rule // $data.networkQuota.securityGroupRule // $data.networkQuota.security_group_rule // null) | limit)
      }
    }
  ' 2>/dev/null
}

_cb_project_quota_print_group() {
  local title="$1" quota_json="$2" group key value display_value
  case "$title" in
    Compute) group="compute" ;;
    Volume) group="volume" ;;
    Network) group="network" ;;
    *) return 1 ;;
  esac
  echo "   [$title]"
  while IFS=$'\t' read -r key value; do
    [[ -z "$key" ]] && continue
    display_value="$value"
    [[ "$value" == "-1" ]] && display_value="-1 (무제한)"
    printf "   %-28s : %s\n" "$key" "$display_value"
  done < <(echo "$quota_json" | $JQ_CMD -r --arg group "$group" \
    '.[$group] | to_entries[] | [.key, (if .value == null then "—" else (.value | tostring) end)] | @tsv')
  echo ""
}

_cb_project_quota_mutable_fields() {
  local quota_json="$1"
  echo "$quota_json" | $JQ_CMD -c '{
    compute: {
      cores: .compute.cores,
      instances: .compute.instances,
      ram: .compute.ram,
      key_pairs: .compute.key_pairs,
      metadata_items: .compute.metadata_items
    },
    volume: {
      volumes: .volume.volumes,
      snapshots: .volume.snapshots,
      backups: .volume.backups,
      gigabytes: .volume.gigabytes,
      groups: .volume.groups,
      backup_gigabytes: .volume.backup_gigabytes
    },
    network: {
      floatingip: .network.floatingip,
      network: .network.network,
      port: .network.port,
      router: .network.router,
      subnet: .network.subnet,
      security_group: .network.security_group,
      security_group_rule: .network.security_group_rule
    }
  }' 2>/dev/null
}

_cb_project_quota_check_business_response() {
  local response="$1" action="$2" return_code message
  return_code=$(echo "$response" | $JQ_CMD -r '.returnCode // empty' 2>/dev/null)
  case "$return_code" in
    ""|200|201) return 0 ;;
  esac

  message=$(echo "$response" | $JQ_CMD -r '.returnMessage // .message // .data.message // "—"' 2>/dev/null)
  echo ""
  echo "❌ $action에 실패했습니다. (returnCode: $return_code)"
  echo "   Message: $message"
  echo ""
  read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
  return 3
}

_cb_project_quota_fetch() {
  local out_var="$1" project_id="$2" raw_response api_rc
  local url="${DOMAIN%/}/identity/projects/${project_id}/quota?providerId=${PROVIDER_ID}"

  cb_common_auth_get_into raw_response "$url" \
    -H "X-Project-Id: $project_id" \
    -H "X-Provider-Id: $PROVIDER_ID" || true
  _cb_select_check_api_response raw_response "$JQ_CMD"
  api_rc=$?
  [[ $api_rc -ne 0 ]] && return "$api_rc"
  _cb_project_quota_check_business_response "$raw_response" "프로젝트 쿼터 조회" || return $?
  printf -v "$out_var" '%s' "$raw_response"
}

_cb_project_quota_apply_unlimited() {
  local project_id="$1" payload="$2" response api_rc
  local url="${DOMAIN%/}/identity/projects/${project_id}/quota"

  cb_common_auth_request_into response PUT "$url" \
    -H "X-Project-Id: $project_id" \
    -H "X-Provider-Id: $PROVIDER_ID" \
    -d "$payload" || true
  _cb_select_check_api_response response "$JQ_CMD"
  api_rc=$?
  [[ $api_rc -ne 0 ]] && return "$api_rc"
  _cb_project_quota_check_business_response "$response" "프로젝트 쿼터 변경"
}

_cb_project_quota_review() {
  local project_id="$1" project_name="$2" response quota_json mutable_json changes_json payload answer
  local missing_count remaining

  if [[ "$project_id" == all-* || "$project_name" == "all" ]]; then
    echo ""
    echo "ℹ️ all 항목은 쿼터 조회·변경 대상이 아닙니다."
    return 0
  fi

  echo ""
  echo "⏳ 프로젝트 쿼터 조회 중..."
  _cb_project_quota_fetch response "$project_id" || return $?
  quota_json=$(_cb_project_quota_normalize "$response")
  if [[ -z "$quota_json" ]] || [[ $(echo "$quota_json" | $JQ_CMD '[.[][] | select(. != null)] | length' 2>/dev/null) -eq 0 ]]; then
    echo ""
    echo "❌ 쿼터 응답을 해석할 수 없습니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi

  echo ""
  echo "📄 쿼터 확인 결과"
  printf "   %-20s : %s\n" "Project" "$project_name"
  printf "   %-20s : %s\n" "Project ID" "$project_id"
  echo ""
  _cb_project_quota_print_group Compute "$quota_json"
  _cb_project_quota_print_group Volume "$quota_json"
  _cb_project_quota_print_group Network "$quota_json"

  mutable_json=$(_cb_project_quota_mutable_fields "$quota_json")
  missing_count=$(echo "$mutable_json" | $JQ_CMD '[.[][] | select(. == null)] | length' 2>/dev/null || echo 1)
  if [[ "$missing_count" -ne 0 ]]; then
    echo "❌ 수정 가능한 쿼터 일부를 응답에서 확인할 수 없습니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi
  changes_json=$(echo "$mutable_json" | $JQ_CMD -c '
    with_entries(
      .value |= with_entries(
        .value as $value |
        select($value != null and ($value | tostring | test("^-?[0-9]+$")) and ($value | tostring) != "-1") |
        .value = -1
      )
    )
  ' 2>/dev/null)
  remaining=$(echo "$changes_json" | $JQ_CMD '[.[][]] | length' 2>/dev/null || echo 0)
  if [[ "$remaining" -eq 0 ]]; then
    echo "✅ 조회된 모든 프로젝트 쿼터가 이미 무제한(-1)으로 설정되어 있습니다."
    echo ""
    read -rp "Enter를 누르면 이미지 선택 단계로 진행합니다... " _
    return 0
  fi

  printf "  ${CYAN}[y]${NC} 제한된 쿼터를 모두 무제한(-1)으로 변경\n"
  printf "  ${CYAN}[n]${NC} 쿼터를 변경하지 않고 현재 프로젝트로 진행\n"
  printf "  ${CYAN}[b]${NC} 프로젝트 선택으로 돌아가기\n"
  printf "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  echo ""
  while true; do
    read -rp "Select (y / n / b / 0, Enter=n) > " answer
    case "$answer" in
      y|Y) break ;;
      ""|n|N)
        echo "ℹ️ 프로젝트 쿼터를 변경하지 않고 현재 설정으로 진행합니다."
        return 0
        ;;
      b|B) return 4 ;;
      0) return 5 ;;
      *) echo "❌ y, n, b, 0 중 하나를 입력하세요. (Enter=n)" ;;
    esac
  done

  payload='{
    "computeQuota": {
      "cores": -1,
      "instances": -1,
      "ram": -1,
      "keyPairs": -1,
      "metadataItems": -1
    },
    "volumeQuota": {
      "volumes": -1,
      "snapshots": -1,
      "backups": -1,
      "gigabytes": -1,
      "groups": -1,
      "backupGigabytes": -1
    },
    "networkQuota": {
      "floatingip": -1,
      "network": -1,
      "port": -1,
      "router": -1,
      "subnet": -1,
      "securityGroup": -1,
      "securityGroupRule": -1
    }
  }'
  echo ""
  echo "🔄 프로젝트 쿼터 변경 중..."
  _cb_project_quota_apply_unlimited "$project_id" "$payload" || return $?

  _cb_project_quota_fetch response "$project_id" || return $?
  quota_json=$(_cb_project_quota_normalize "$response")
  mutable_json=$(_cb_project_quota_mutable_fields "$quota_json")
  remaining=$(echo "$mutable_json" | $JQ_CMD '[.[][] | select((. | tostring) != "-1")] | length' 2>/dev/null || echo 1)
  if [[ "$remaining" -ne 0 ]]; then
    echo ""
    echo "❌ 쿼터 변경 후 무제한(-1) 반영을 확인하지 못했습니다."
    echo ""
    read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다... " _
    return 3
  fi

  echo ""
  echo "✅ 제한된 쿼터를 모두 무제한(-1)으로 변경했습니다."
  echo ""
  echo "잠시 후 이미지 선택 단계로 진행합니다..."
  sleep 1.5
}

# 프로젝트 목록 표시·선택, PROJECT_ID export (선행: cb_common → JQ_CMD·env)
select_contrabass_project() {
  local _saved_provider="${PROVIDER_ID:-}" _saved_provider_name="${PROVIDER_NAME:-}"
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  [[ -n "$_saved_provider" ]] && export PROVIDER_ID="$_saved_provider"
  [[ -n "$_saved_provider_name" ]] && export PROVIDER_NAME="$_saved_provider_name"

  local projects_url="${DOMAIN%/}/provider/projects?page=0&size=2000"
  _cb_print_selected_resources_summary project

  local request_headers=(
    -H "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    -H "Accept: application/json, text/plain, */*"
    -H "X-Provider-Id: $PROVIDER_ID"
  )
  [[ -n "${PROVIDER_NAME:-}" ]] && request_headers+=(-H "X-Provider-Name: $PROVIDER_NAME")

  local projects_resp
  cb_common_auth_get_into projects_resp "$projects_url" "${request_headers[@]}" || true

  _cb_select_check_api_response projects_resp "$JQ_CMD"
  local _api_rc=$?
  if [[ $_api_rc -ne 0 ]]; then
    return $_api_rc
  fi

  # data[0].providers[] 에서 id==PROVIDER_ID 인 항목의 children[] 추출
  local -a project_ids=()
  local -a project_names=()
  local children_json
  children_json=$(echo "$projects_resp" | $JQ_CMD -c --arg pid "$PROVIDER_ID" '[.data[0].providers[]? | select(.id == $pid)][0] | .children // empty' 2>/dev/null)

  if [[ -n "$children_json" && "$children_json" != "null" ]]; then
    local count
    count=$(echo "$children_json" | $JQ_CMD 'length' 2>/dev/null || echo "0")
    for ((i=0; i<count; i++)); do
      local pid pname
      pid=$(echo "$children_json" | $JQ_CMD -r ".[$i] | .id // empty" 2>/dev/null)
      pname=$(echo "$children_json" | $JQ_CMD -r ".[$i] | .name // empty" 2>/dev/null)
      if [[ -n "$pid" && "$pid" != "null" ]]; then
        project_ids+=("$pid")
        project_names+=("${pname:-$pid}")
      fi
    done
  fi

  local project_count=${#project_ids[@]}
  if [[ $project_count -eq 0 ]]; then
    : "${YELLOW:=}" "${NC:=}"
    local _prov_label="${PROVIDER_NAME:-}"
    [[ -n "$_prov_label" && "$_prov_label" != "${PROVIDER_ID:-}" ]] && _prov_label="${_prov_label} (${PROVIDER_ID})"
    [[ -z "$_prov_label" ]] && _prov_label="${PROVIDER_ID:-(not set)}"
    echo ""
    echo "⚠️ 조회된 프로젝트가 없습니다."
    echo ""
    echo -e "   ${YELLOW}선택한 공급자(${_prov_label})에 연결된 프로젝트가 없습니다.${NC}"
    echo "   해당 공급자에 프로젝트를 생성하거나, 프로젝트가 있는 공급자를 선택하세요."
    echo ""
    echo "📄 API 응답 일부:"
    echo "$projects_resp" | $JQ_CMD '.' 2>/dev/null | head -12 || echo "$projects_resp" | head -8
    echo ""
    echo "   [b] 공급자 선택으로 돌아가기"
    echo "   [0] 환경 설정 메뉴로 돌아가기"
    echo ""
    local _empty_choice
    while true; do
      read -rp "Select (b / 0) > " _empty_choice
      case "$_empty_choice" in
        b|B) return 2 ;;
        0) return 5 ;;
        *)
          echo "❌ b 또는 0 중 하나를 입력하세요."
          sleep 0.9
          ;;
      esac
    done
  fi

  echo "🔎 선택 가능한 프로젝트 목록"
  echo ""

  local max_nw=0
  local _i
  for ((_i=0; _i<project_count; _i++)); do
    [[ ${#project_names[$_i]} -gt $max_nw ]] && max_nw=${#project_names[$_i]}
  done

  for ((i=0; i<project_count; i++)); do
    printf "  ${CYAN}[%d]${NC} %-*s  (%s)\n" "$((i+1))" "$max_nw" "${project_names[$i]}" "${project_ids[$i]}"
  done
  echo ""
  printf "  ${CYAN}[m]${NC} ID 직접 입력\n"
  printf "  ${CYAN}[b]${NC} 공급자 선택으로 돌아가기\n"
  printf "  ${CYAN}[0]${NC} 환경 설정 메뉴로 돌아가기\n"
  echo ""

  local selected_id selected_name
  while true; do
    read -rp "Select (1-${project_count} / m / b / 0) > " project_choice

    if [[ "$project_choice" == "b" || "$project_choice" == "B" ]]; then
      return 2
    fi
    if [[ "$project_choice" == "0" ]]; then
      return 5
    fi
    if [[ "$project_choice" == "m" || "$project_choice" == "M" ]]; then
      while true; do
        read -rp "✏️  PROJECT_ID (b: 취소) > " manual_project
        case "$manual_project" in
          b|B)
            printf '\033[2A\033[J'
            continue 2
            ;;
        esac
        if [[ -z "$manual_project" ]]; then
          echo "❌ 입력이 비어 있습니다."
          sleep 0.9
          printf '\033[3A\033[J'
          continue 2
        fi
        if ! is_valid_contrabass_resource_id "$manual_project"; then
          echo "❌ PROJECT_ID 형식이 올바르지 않습니다."
          echo "   UUID 형식으로 입력하세요. (예: c135efc5-9ec4-44ad-9a8f-aa659e9c371e)"
          sleep 1.5
          printf '\033[3A\033[J'
          continue
        fi
        selected_id="$manual_project"
        selected_name="$manual_project"
        break 2
      done
    elif [[ "$project_choice" =~ ^[0-9]+$ ]] && [[ "$project_choice" -ge 1 && "$project_choice" -le "$project_count" ]]; then
      local idx=$((project_choice-1))
      selected_id="${project_ids[$idx]}"
      selected_name="${project_names[$idx]}"
      break
    else
      echo "❌ 잘못된 입력입니다. 1-${project_count}, m, b, 0 중 하나를 입력하세요."
      sleep 0.9
      # 프롬프트·입력 줄 + 오류 줄을 지우고 다음 read에서 프롬프트만 다시 표시
      printf '\033[2A\033[J'
    fi
  done

  if [[ -n "$selected_id" ]]; then
    export PROJECT_ID="$selected_id"
    export PROJECT_NAME="${selected_name:-}"
    _cb_project_quota_review "$PROJECT_ID" "$PROJECT_NAME" || return $?
    return 0
  fi
  return 1
}
