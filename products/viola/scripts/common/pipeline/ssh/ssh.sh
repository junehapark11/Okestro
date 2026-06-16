#!/bin/bash
# Biz-cluster SSH 모듈 로더 (ControlMaster·config·원격 실행)
# pipeline-env.sh 에서 env 헬퍼 로드 후 source.

__VL_PIPELINE_SSH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck disable=SC1091
source "${__VL_PIPELINE_SSH_DIR}/biz-ssh-config.sh"
# shellcheck disable=SC1091
source "${__VL_PIPELINE_SSH_DIR}/biz-ssh-session.sh"
# shellcheck disable=SC1091
source "${__VL_PIPELINE_SSH_DIR}/biz-ssh-exec.sh"
# shellcheck disable=SC1091
source "${__VL_PIPELINE_SSH_DIR}/biz-ssh-scp.sh"
# shellcheck disable=SC1091
source "${__VL_PIPELINE_SSH_DIR}/biz-ssh-prompt.sh"
