#!/bin/bash
# 런타임 코드 루트와 사용자 데이터 루트를 분리한다.
# 개발 저장소에서는 둘 다 저장소 루트이며, 사용자 배포본에서는
# 코드가 .runtime, 설정·로그·결과가 배포 루트에 위치한다.

if [[ "${LIB_LAYOUT_LOADED:-}" == "true" ]]; then
  return 0 2>/dev/null || exit 0
fi
export LIB_LAYOUT_LOADED="true"

# $1 = 호출 스크립트가 위치한 디렉터리
au_init_layout() {
  local caller_dir="${1:-}"
  local runtime_root="" data_root=""

  if [[ -n "${AU_RUNTIME_ROOT:-}" && -d "$AU_RUNTIME_ROOT/lib" ]]; then
    runtime_root="$(cd "$AU_RUNTIME_ROOT" && pwd)"
  elif [[ -n "$caller_dir" && -d "$caller_dir/.runtime/lib" ]]; then
    runtime_root="$(cd "$caller_dir/.runtime" && pwd)"
  elif [[ -n "$caller_dir" && -d "$caller_dir/lib" ]]; then
    runtime_root="$(cd "$caller_dir" && pwd)"
  fi

  if [[ -n "${AU_DATA_ROOT:-}" && -d "$AU_DATA_ROOT/config" ]]; then
    data_root="$(cd "$AU_DATA_ROOT" && pwd)"
  elif [[ -n "$caller_dir" && -d "$caller_dir/.runtime/lib" ]]; then
    data_root="$(cd "$caller_dir" && pwd)"
  else
    data_root="$runtime_root"
  fi

  [[ -n "$runtime_root" && -n "$data_root" ]] || return 1
  export AU_RUNTIME_ROOT="$runtime_root"
  export AU_DATA_ROOT="$data_root"
  export AU_CONFIG_ROOT="${AU_CONFIG_ROOT:-$AU_DATA_ROOT/config}"
  export AU_LOG_ROOT="${AU_LOG_ROOT:-$AU_DATA_ROOT/logs}"
  if [[ -d "$AU_DATA_ROOT/report" || "$AU_DATA_ROOT" != "$AU_RUNTIME_ROOT" ]]; then
    export AU_RESULTS_ROOT="${AU_RESULTS_ROOT:-$AU_DATA_ROOT/report}"
  else
    export AU_RESULTS_ROOT="${AU_RESULTS_ROOT:-$AU_DATA_ROOT/report}"
  fi
  export LOG_ROOT="$AU_LOG_ROOT"
  export COMMON_TOOLS_ROOT="${COMMON_TOOLS_ROOT:-$AU_RUNTIME_ROOT}"
  export TC_REPORT_REPO_ROOT="${TC_REPORT_REPO_ROOT:-$AU_RUNTIME_ROOT}"
  export TC_REPORT_RESULTS_ROOT="${TC_REPORT_RESULTS_ROOT:-$AU_RESULTS_ROOT}"
  export REPORT_MERGE_REPO_ROOT="${REPORT_MERGE_REPO_ROOT:-$AU_RUNTIME_ROOT}"
  export REPORT_MERGE_RESULTS_ROOT="${REPORT_MERGE_RESULTS_ROOT:-$AU_RESULTS_ROOT}"
  mkdir -p "$AU_LOG_ROOT" "$AU_RESULTS_ROOT" 2>/dev/null || true
}

au_product_config_dir() {
  local product="$1"
  if [[ -n "${AU_CONFIG_ROOT:-}" && -f "$AU_CONFIG_ROOT/$product/env.sh.template" ]]; then
    printf '%s\n' "$AU_CONFIG_ROOT/$product"
    return 0
  fi
  if [[ -n "${AU_RUNTIME_ROOT:-}" && -f "$AU_RUNTIME_ROOT/products/$product/config/env.sh.template" ]]; then
    printf '%s\n' "$AU_RUNTIME_ROOT/products/$product/config"
    return 0
  fi
  printf '%s\n' "${AU_RUNTIME_ROOT}/products/$product/config"
}
