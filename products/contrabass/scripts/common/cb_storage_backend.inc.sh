#!/bin/bash
# CONTRABASS 스토리지 백엔드 조회·검증 공통 함수.

[[ "${CB_STORAGE_BACKEND_INC_LOADED:-}" == "true" ]] && return 0
CB_STORAGE_BACKEND_INC_LOADED=true

# GET 응답을 변수에 저장한다. 0=2xx, 1=HTTP 오류, 2=전송 오류.
_cb_storage_backend_get_into() {
  local out_var="$1" url="$2"
  local raw_response rc
  if ! declare -f cb_common_auth_get_into >/dev/null 2>&1; then
    return 2
  fi
  cb_common_auth_get_into raw_response "$url" \
    -H "X-Project-Id: ${PROJECT_ID:-}" \
    -H "X-Provider-Id: ${PROVIDER_ID:-}"
  rc=$?
  CB_STORAGE_BACKEND_LOOKUP_HTTP="${CB_COMMON_HTTP_CODE:-}"
  CB_STORAGE_BACKEND_LOOKUP_RESPONSE="${CB_COMMON_HTTP_BODY:-}"
  printf -v "$out_var" '%s' "${CB_COMMON_HTTP_BODY:-}"
  return "$rc"
}

_cb_storage_backend_extract_array() {
  echo "$1" | "${JQ_CMD:-jq}" -c '
    if (.data | type == "array") then .data
    elif (.data.volumeTypes | type == "array") then .data.volumeTypes
    elif (.data.list | type == "array") then .data.list
    elif (.data.volumeType != null) then [.data.volumeType]
    elif (.volumeTypes | type == "array") then .volumeTypes
    elif (.content | type == "array") then .content
    else null end
  ' 2>/dev/null
}

# 전역 CB_STORAGE_VOLUME_TYPES_JSON에 볼륨 타입 배열을 저장한다.
# 0=API 정상(목록이 비어 있을 수 있음), 2=모든 조회 실패/응답 파싱 실패.
cb_storage_volume_types_fetch() {
  local response array_json count url
  local api_success=0 parsed_success=0
  CB_STORAGE_VOLUME_TYPES_JSON="[]"
  CB_STORAGE_BACKEND_LOOKUP_HTTP=""
  CB_STORAGE_BACKEND_LOOKUP_RESPONSE=""

  for url in \
    "${DOMAIN%/}/block-storage/volumes/volume-type?size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type?projectId=${PROJECT_ID:-}&size=2000&page=0" \
    "${DOMAIN%/}/block-storage/volumes/volume-type"
  do
    if _cb_storage_backend_get_into response "$url"; then
      api_success=1
      array_json=$(_cb_storage_backend_extract_array "$response")
      [[ -z "$array_json" || "$array_json" == "null" ]] && continue
      parsed_success=1
      count=$(echo "$array_json" | "${JQ_CMD:-jq}" 'length' 2>/dev/null) || continue
      if [[ "$count" =~ ^[0-9]+$ ]] && (( count > 0 )); then
        CB_STORAGE_VOLUME_TYPES_JSON="$array_json"
        return 0
      fi
    fi
  done

  [[ $api_success -eq 1 && $parsed_success -eq 1 ]] && return 0
  return 2
}

# 전역 CB_STORAGE_BACKEND_NAMES에 확인된 백엔드 이름을 줄 단위로 저장한다.
# 전역 CB_STORAGE_BACKENDS_TSV에는 "이름<TAB>상태"를 저장한다.
cb_storage_backend_fetch_names() {
  local response array_json
  CB_STORAGE_BACKEND_NAMES=""
  CB_STORAGE_BACKENDS_TSV=""
  CB_STORAGE_BACKEND_LOOKUP_HTTP=""
  CB_STORAGE_BACKEND_LOOKUP_RESPONSE=""

  _cb_storage_backend_get_into response \
    "${DOMAIN%/}/block-storage/storage-back-end?size=2000&page=0" || return 2

  array_json=$(echo "$response" | "${JQ_CMD:-jq}" -c '
    if (.data | type == "array") then .data else null end
  ' 2>/dev/null) || return 2
  [[ -z "$array_json" || "$array_json" == "null" ]] && return 2

  CB_STORAGE_BACKENDS_TSV=$(echo "$array_json" | "${JQ_CMD:-jq}" -r '
    def backend_name:
      (.capabilities.volumeBackendName // .volumeBackendName // .volume_backend_name // "") as $direct
      | if ($direct | length) > 0 then $direct
        else ((.name // "")
          | if contains("@") then (split("@")[1] | split("#")[0]) else "" end)
        end;
    def backend_state:
      (.capabilities.backendState // .backendState // "unknown")
      | tostring | ascii_downcase
      | if . == "up" or . == "down" then . else "unknown" end;
    [
      .[]?
      | {name: backend_name, state: backend_state}
      | select(.name != "")
    ]
    | sort_by(.name)
    | group_by(.name)
    | map({
        name: .[0].name,
        state: (if any(.[]; .state == "up") then "up"
                elif any(.[]; .state == "down") then "down"
                else "unknown" end)
      })
    | .[]
    | [.name, .state]
    | @tsv
  ' 2>/dev/null) || return 2

  CB_STORAGE_BACKEND_NAMES=$(printf '%s\n' "$CB_STORAGE_BACKENDS_TSV" | \
    "${JQ_CMD:-jq}" -Rr 'select(length > 0) | split("\t")[0]' 2>/dev/null) || return 2
  return 0
}

# 0=존재, 1=정상 조회했지만 없음, 2=조회 실패.
cb_storage_backend_exists() {
  local expected="$1"
  [[ -z "$expected" || "$expected" == "null" ]] && return 0
  cb_storage_backend_fetch_names || return 2
  printf '%s\n' "$CB_STORAGE_BACKEND_NAMES" | grep -Fqx -- "$expected"
}

# 생성된 볼륨 타입 상세의 volume_backend_name을 검증한다.
# 0=일치, 1=불일치, 2=조회 실패.
cb_storage_backend_verify_volume_type() {
  local volume_type_id="$1" expected="$2" response observed
  CB_STORAGE_BACKEND_OBSERVED=""
  [[ -z "$expected" || "$expected" == "null" ]] && return 0
  [[ -z "$volume_type_id" || "$volume_type_id" == "null" ]] && return 2

  _cb_storage_backend_get_into response \
    "${DOMAIN%/}/block-storage/volumes/volume-type/${volume_type_id}" || return 2
  observed=$(echo "$response" | "${JQ_CMD:-jq}" -r '
    .data.volumeType.extraSpecs.volume_backend_name //
    .data.volumeType.extra_specs.volume_backend_name //
    .data.volumeType.volumeType.extraSpecs.volume_backend_name //
    .data.volumeType.volumeType.extra_specs.volume_backend_name //
    .data.extraSpecs.volume_backend_name //
    .data.extra_specs.volume_backend_name //
    .volumeType.extraSpecs.volume_backend_name //
    .extraSpecs.volume_backend_name // empty
  ' 2>/dev/null) || return 2
  CB_STORAGE_BACKEND_OBSERVED="$observed"
  [[ "$observed" == "$expected" ]]
}
