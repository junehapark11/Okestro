#!/bin/bash
# K8s API curl 래퍼 진입점 — env_setup(프로바이더/노드 자동 설정) 및 문서에서 참조.
# 실제 구현: vl_http.sh (api_get_with_status, parse_api_response 등)

_cc_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${_cc_dir}/vl_http.sh"
unset _cc_dir
