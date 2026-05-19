#!/bin/bash

# Contrabass 3.0.4 Automation Script
# 현재 스크립트의 디렉토리로 이동
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SCRIPT_DIR
cd "$SCRIPT_DIR"

source ./common/common_ui.sh
source ./common/common_check.sh
# env_setup.sh: 반드시 main.sh 기준 절대 경로로 로드 (다른 스크립트가 SCRIPT_DIR을 덮어써도 무관)
_LOAD_ENV_SETUP="${SCRIPT_DIR}/common/config/env_setup.sh"
if [[ ! -f "$_LOAD_ENV_SETUP" ]]; then
  echo "오류: env_setup.sh를 찾을 수 없습니다: $_LOAD_ENV_SETUP"
  exit 1
fi
source "$_LOAD_ENV_SETUP"
if ! declare -f input_env_values &>/dev/null || ! declare -f show_current_env &>/dev/null; then
  echo "오류: env_setup.sh 로드 후 input_env_values/show_current_env가 없습니다. 경로: $_LOAD_ENV_SETUP"
  exit 1
fi
unset _LOAD_ENV_SETUP

# 토큰 로그 파일 삭제 함수 (간단 버전)
cleanup_token_logs() {
    # SCRIPT_DIR 환경변수를 우선 사용, 없으면 BASH_SOURCE[0] 사용, 그것도 없으면 현재 디렉토리
    local script_dir="${SCRIPT_DIR:-}"
    if [[ -z "$script_dir" ]]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" 2>/dev/null || script_dir="$(pwd)"
    fi
    
    # 로그 파일 삭제 (여러 경로 시도)
    for log_file in \
        "$script_dir/logs/token_refresh.log" \
        "$script_dir/logs/token_daemon.log" \
        "$(pwd)/logs/token_refresh.log" \
        "$(pwd)/logs/token_daemon.log" \
        "/Users/geonwoo/Desktop/contrabass-3.0.4-automation/logs/token_refresh.log" \
        "/Users/geonwoo/Desktop/contrabass-3.0.4-automation/logs/token_daemon.log"; do
        if [[ -f "$log_file" ]]; then
            rm -f "$log_file" 2>/dev/null && echo "✅ Log file removed: $log_file" || true
        fi
    done
    
    # PID 파일 삭제 (여러 경로 시도)
    for pid_file in \
        "$script_dir/logs/token_daemon_contrabass.pid" \
        "$script_dir/logs/token_daemon_bf.pid" \
        "$script_dir/logs/token_daemon_ceph.pid" \
        "$(pwd)/logs/token_daemon_contrabass.pid" \
        "$(pwd)/logs/token_daemon_bf.pid" \
        "$(pwd)/logs/token_daemon_ceph.pid" \
        "/Users/geonwoo/Desktop/contrabass-3.0.4-automation/logs/token_daemon_contrabass.pid" \
        "/Users/geonwoo/Desktop/contrabass-3.0.4-automation/logs/token_daemon_bf.pid" \
        "/Users/geonwoo/Desktop/contrabass-3.0.4-automation/logs/token_daemon_ceph.pid"; do
        if [[ -f "$pid_file" ]]; then
            rm -f "$pid_file" 2>/dev/null && echo "✅ PID file removed: $pid_file" || true
        fi
    done
}

# 스크립트 종료 시 토큰 데몬 자동 중지
cleanup_on_exit() {
    # 중복 실행 방지
    if [[ "${CLEANUP_DONE:-false}" == "true" ]]; then
        return 0
    fi
    export CLEANUP_DONE=true
    
    echo ""
    echo "🛑 [TOKEN] Script exit detected, stopping token daemon..."
    
    # SCRIPT_DIR 환경변수 우선 사용 (스크립트 시작 시 설정됨)
    local script_dir="${SCRIPT_DIR:-}"
    if [[ -z "$script_dir" ]]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" 2>/dev/null || script_dir="$(pwd)"
    fi
    
    local pid_file
    local pid
    
    # 모든 가능한 경로에서 PID 파일 찾기 및 삭제
    for test_dir in "$script_dir" "$(pwd)" "/Users/geonwoo/Desktop/contrabass-3.0.4-automation"; do
        # Contrabass 토큰 데몬 종료
        pid_file="$test_dir/logs/token_daemon_contrabass.pid"
        if [[ -f "$pid_file" ]]; then
            pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]')
            if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null
                echo "✅ Contrabass token daemon stopped (PID: $pid)"
            fi
            rm -f "$pid_file" 2>/dev/null && echo "✅ Contrabass PID file removed: $pid_file" || true
        fi
        
        # BF 토큰 데몬 종료
        pid_file="$test_dir/logs/token_daemon_bf.pid"
        if [[ -f "$pid_file" ]]; then
            pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]')
            if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null
                echo "✅ BF token daemon stopped (PID: $pid)"
            fi
            rm -f "$pid_file" 2>/dev/null && echo "✅ BF PID file removed: $pid_file" || true
        fi
        
        # Ceph 토큰 데몬 종료
        pid_file="$test_dir/logs/token_daemon_ceph.pid"
        if [[ -f "$pid_file" ]]; then
            pid=$(cat "$pid_file" 2>/dev/null | tr -d '[:space:]')
            if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null
                echo "✅ Ceph token daemon stopped (PID: $pid)"
            fi
            rm -f "$pid_file" 2>/dev/null && echo "✅ Ceph PID file removed: $pid_file" || true
        fi
    done
    
    # 토큰 로그 정리
    echo "🧹 [TOKEN] Cleaning up token logs..."
    cleanup_token_logs
    echo "🛑 [TOKEN] Cleanup completed"
    
}

# JSON 파서 선택 함수
select_json_parser() {
  while true; do
    clear
    print_header "SELECT JSON PARSER"
    cat <<EOF
-----------------------------------------------------------------------------------
[ JSON PARSER SELECTION ]

 1) jq Version
     📋 필요사항: curl, jq (시스템 설치 또는 프로젝트 바이너리)
     🔧 설치: brew install jq (macOS) / apt install jq (Ubuntu)
     📦 또는 프로젝트 jq 바이너리 자동 사용
     $(check_curl_status)
     $(check_jq_status)
     
 0) Exit
-----------------------------------------------------------------------------------
EOF
    read -rp "Select> " parser
    case "$parser" in
      1)
        # jq 버전 - 의존성 확인
        if ! check_curl || ! check_jq; then
          echo "❌ 필요한 도구가 설치되지 않았습니다."
          echo "🔧 설치 방법:"
          echo "   macOS: brew install curl jq"
          echo "   Ubuntu/Debian: sudo apt install -y curl jq"
          echo "   CentOS/RHEL: sudo yum install -y curl jq"
          read -rp "Press Enter to continue..." _
          continue
        fi
        
        echo "✅ jq 선택됨"
        echo "📦 경로: jq"
        JSON_PARSER="jq"
        JQ_PATH="jq"
        return 0
        ;;
      0) return 100 ;;  # Exit
      *) echo "❌ Invalid input."; sleep 1 ;;
    esac
  done
}

# Contrabass 3.0.4 함수 불러오기
source ./contrabass_3.0.4/cb_main.sh

# common/env.sh 단일 변수 갱신 (환경 설정 메뉴 4·5 등)
_cb_write_env_var() {
  local name="$1" val="$2"
  local ENV_FILE="./common/env.sh"
  [[ -z "$val" ]] && return 0
  if grep -q "^export ${name}=" "$ENV_FILE" 2>/dev/null; then
    if [[ "$(uname -s)" == "Darwin" ]]; then
      sed -i '' "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
    else
      sed -i "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
    fi
  else
    echo "export ${name}=\"${val}\"" >> "$ENV_FILE"
  fi
  source "$ENV_FILE"
}

# BF 3.0.4.23 함수 불러오기
source ./BF_3.0.4.23/bf_main.sh

# Ceph SDS+ 함수 불러오기
if [[ -f "./ceph_sds_plus/ceph_main.sh" ]]; then
  source ./ceph_sds_plus/ceph_main.sh
fi

# 모든 모듈 로드 후 cleanup_on_exit trap 재설정 (BF 모듈의 trap이 덮어쓴 경우 대비)
# INT/TERM 시그널: cleanup 후 즉시 종료
trap 'cleanup_on_exit; exit 0' INT TERM
# EXIT 시그널: cleanup만 실행 (정상 종료 시)
trap 'if [[ "${CLEANUP_DONE:-false}" != "true" ]]; then cleanup_on_exit; fi' EXIT

# ─────────────────────────────────────────────────────────────
# 메인 루프: 1) JSON 파서 → 2) Contrabass 메뉴
# ─────────────────────────────────────────────────────────────
while true; do
  select_json_parser
  [[ $? -eq 100 ]] && { echo "🔚 Exiting"; break; }

  while true; do
    clear
    print_header "CONTRABASS SDS+ MENU"

    cat <<EOF
----------------------------------------------------------------------
API AUTOMATION MENU >

 1) CONTRABASS 3.0.4 (자동 토큰 관리)
 2) BF 3.0.4 (기능 테스트)
 3) Ceph SDS+ (스토리지 테스트)
 0) Exit TEST
----------------------------------------------------------------------
EOF

    read -rp "Select> " main_choice
    case "$main_choice" in
      1)
        PRODUCT="CONTRABASS"
        ;;
      2)
        PRODUCT="BF"
        ;;
      3)
        PRODUCT="Ceph"
        ;;
      0)
        echo "🔚 Exiting"
        break
        ;;
      *)
        echo "❌ Invalid input."
        sleep 1
        continue
        ;;
    esac
    
    # 환경변수 설정 메뉴 (Ceph는 1번 선택 시 공급자 선택만 진행)
    # env_setup.sh 재로드 (cb_main.sh 등이 SCRIPT_DIR을 덮어쓰므로 PROJECT_ROOT 사용)
    if [[ -f "${PROJECT_ROOT}/common/config/env_setup.sh" ]]; then
      source "${PROJECT_ROOT}/common/config/env_setup.sh"
    fi
    while true; do
      clear
      print_header "환경변수 설정"
      echo "📍 제품: $PRODUCT ｜ 환경 설정"
      echo ""
      echo "1) 환경변수 설정 (새로 입력)"
      echo "2) 기존 설정 사용"
      echo "3) 현재 설정 확인"
      if [[ "$main_choice" == "1" ]]; then
        echo "4) 프로젝트 재선택 (환경변수 설정 완료 후 사용)"
        echo "5) 이미지 재선택 (환경변수 설정 완료 후 사용)"
      fi
      echo "0) ❮❮ 이전항목으로 돌아가기"
      echo ""
      printf "Select> "
      read -r env_setup_choice
      env_setup_choice="${env_setup_choice//[[:space:]]/}"
      env_setup_choice="${env_setup_choice:0:1}"
      [[ "$env_setup_choice" == "１" ]] && env_setup_choice="1"
      [[ "$env_setup_choice" == "２" ]] && env_setup_choice="2"
      [[ "$env_setup_choice" == "３" ]] && env_setup_choice="3"
      [[ "$env_setup_choice" == "４" ]] && env_setup_choice="4"
      [[ "$env_setup_choice" == "５" ]] && env_setup_choice="5"
      [[ "$env_setup_choice" == "０" ]] && env_setup_choice="0"
      case "$env_setup_choice" in
        1)
          if [[ "$PRODUCT" == "Ceph" ]]; then
            # Ceph: 환경변수 입력 대신 공급자 선택만 진행
            source ./common/env.sh 2>/dev/null || true
            ENV_FILE="./common/env.sh"
            _write_env_var() {
              local name="$1" val="$2"
              [[ -z "$val" ]] && return 0
              if grep -q "^export ${name}=" "$ENV_FILE" 2>/dev/null; then
                if [[ "$(uname -s)" == "Darwin" ]]; then
                  sed -i '' "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
                else
                  sed -i "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
                fi
              else
                echo "export ${name}=\"${val}\"" >> "$ENV_FILE"
              fi
              source "$ENV_FILE"
            }
            echo ""
            echo "📌 Ceph 공급자(Provider) 선택 (선택한 값은 env.sh에 즉시 저장됩니다)"
            select_ceph_provider
            pvr=$?
            if [[ $pvr -eq 2 ]]; then
              continue
            fi
            if [[ $pvr -ne 0 ]]; then
              echo "❌ 공급자 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var CEPH_PROVIDER_ID "$CEPH_PROVIDER_ID"
            echo "→ env.sh에 CEPH_PROVIDER_ID 반영됨"
            echo ""
            input_result=0
            break
          else
            input_env_values "$PRODUCT"
            input_result=$?
            if [[ $input_result -eq 100 ]]; then
              continue
            elif [[ $input_result -eq 98 ]]; then
              continue
            elif [[ $input_result -eq 99 ]]; then
              break
            elif [[ $input_result -eq 0 ]]; then
              break
            elif [[ $input_result -eq 97 ]]; then
              break
            else
              echo "⚠️ 예상치 못한 리턴 코드: $input_result"
              continue
            fi
          fi
          ;;
        2)
          break
          ;;
        3)
          clear
          print_header "현재 설정 확인"
          echo "📍 제품: $PRODUCT ｜ 환경 설정"
          echo ""
          show_current_env "$PRODUCT"
          echo ""
          read -rp "Enter를 누르면 환경 설정 메뉴로 돌아갑니다. > " _
          ;;
        4)
          if [[ "$main_choice" != "1" ]]; then
            echo "❌ Contrabass(메인 메뉴 1번)에서만 사용할 수 있습니다."
            sleep 2
            continue
          fi
          clear
          print_header "프로젝트 재선택"
          source ./common/env.sh 2>/dev/null || true
          echo "🔄 [TOKEN] Contrabass 토큰 데몬 시작(또는 유지)..."
          if ! start_contrabass_token_daemon; then
            read -rp "Press Enter to continue..." _
            continue
          fi
          source ./common/env.sh
          source ./contrabass_3.0.4/cb_select_provider.sh
          source ./contrabass_3.0.4/cb_select_project.sh
          source ./contrabass_3.0.4/cb_apply_unlimited_quota.sh
          if [[ -z "${PROVIDER_ID:-}" ]]; then
            echo ""
            echo "📌 공급자(PROVIDER_ID)가 없습니다. 먼저 공급자를 선택합니다."
            select_contrabass_provider
            pvr=$?
            if [[ $pvr -eq 2 ]]; then
              read -rp "Press Enter to continue..." _
              continue
            fi
            if [[ $pvr -ne 0 ]]; then
              echo "❌ 공급자 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _cb_write_env_var PROVIDER_ID "$PROVIDER_ID"
            _cb_write_env_var BF_PROVIDER_ID "$PROVIDER_ID"
            echo "→ env.sh에 PROVIDER_ID 반영됨"
          fi
          echo ""
          echo "📌 프로젝트 선택"
          if ! select_contrabass_project; then
            prc=$?
            if [[ $prc -eq 2 ]]; then
              read -rp "Press Enter to continue..." _
              continue
            fi
            echo "❌ 프로젝트 선택이 필요합니다."
            read -rp "Press Enter to continue..." _
            continue
          fi
          _cb_write_env_var PROJECT_ID "$PROJECT_ID"
          echo "→ env.sh에 PROJECT_ID 반영됨"
          echo ""
          source ./common/env.sh
          prompt_apply_unlimited_quota_optional
          echo ""
          read -rp "Press Enter to continue..." _
          ;;
        5)
          if [[ "$main_choice" != "1" ]]; then
            echo "❌ Contrabass(메인 메뉴 1번)에서만 사용할 수 있습니다."
            sleep 2
            continue
          fi
          clear
          print_header "이미지 재선택"
          source ./common/env.sh 2>/dev/null || true
          if [[ -z "${PROVIDER_ID:-}" || -z "${PROJECT_ID:-}" ]]; then
            echo "❌ PROVIDER_ID와 PROJECT_ID가 env.sh에 필요합니다."
            echo "   먼저 「4) 프로젝트 재선택」에서 공급자·프로젝트를 맞추거나, 환경변수 설정(1)으로 입력하세요."
            read -rp "Press Enter to continue..." _
            continue
          fi
          echo "🔄 [TOKEN] Contrabass 토큰 데몬 시작(또는 유지)..."
          if ! start_contrabass_token_daemon; then
            read -rp "Press Enter to continue..." _
            continue
          fi
          source ./common/env.sh
          source ./contrabass_3.0.4/cb_select_image.sh
          echo ""
          echo "📌 이미지 선택"
          if ! select_contrabass_image; then
            rc=$?
            if [[ $rc -eq 2 ]]; then
              read -rp "Press Enter to continue..." _
              continue
            fi
            echo "❌ 이미지 선택이 필요합니다."
            read -rp "Press Enter to continue..." _
            continue
          fi
          _cb_write_env_var IMAGE_ID "$IMAGE_ID"
          echo "→ env.sh에 IMAGE_ID 반영됨"
          echo ""
          read -rp "Press Enter to continue..." _
          ;;
        0)
          break
          ;;
        *)
          echo "❌ Invalid input. (received: '${env_setup_choice}')"
          sleep 1
          ;;
      esac
    done
    
    # 환경변수 설정이 완료되었거나 기존 설정을 사용하기로 한 경우 테스트 실행
    # input_result 97 = 1) 새로 입력 선택 후 "기존 설정 유지" 선택 → 공급자/프로젝트/이미지 선택 없이 직행
    if [[ "$env_setup_choice" == "1" && ($input_result -eq 0 || $input_result -eq 97) ]] || [[ "$env_setup_choice" == "2" ]]; then
      # CONTRABASS 새로 입력 후: DOMAIN 기준으로 BF_DOMAIN, CEPH_DOMAIN을 env.sh에 반영 (같은 베이스 가정)
      if [[ "$main_choice" == "1" && "$env_setup_choice" == "1" && $input_result -eq 0 ]]; then
        source ./common/env.sh 2>/dev/null || true
        if [[ -n "${DOMAIN:-}" && "$DOMAIN" == *"/v1/"* ]]; then
          _base="${DOMAIN%%/v1/*}/v1"
          _env_file="${SCRIPT_DIR:-.}/common/env.sh"
          if [[ -f "$_env_file" ]]; then
            if [[ "$(uname -s)" == "Darwin" ]]; then
              sed -i '' "s|^export[[:space:]]*BF_DOMAIN[[:space:]]*=.*|export BF_DOMAIN=\"${_base}/bootfactory\"|" "$_env_file" 2>/dev/null || true
              sed -i '' "s|^export[[:space:]]*CEPH_DOMAIN[[:space:]]*=.*|export CEPH_DOMAIN=\"${_base}/storage/ceph/api\"|" "$_env_file" 2>/dev/null || true
            else
              sed -i "s|^export[[:space:]]*BF_DOMAIN[[:space:]]*=.*|export BF_DOMAIN=\"${_base}/bootfactory\"|" "$_env_file" 2>/dev/null || true
              sed -i "s|^export[[:space:]]*CEPH_DOMAIN[[:space:]]*=.*|export CEPH_DOMAIN=\"${_base}/storage/ceph/api\"|" "$_env_file" 2>/dev/null || true
            fi
          fi
          unset _base _env_file
        fi
      fi
      case "$main_choice" in
        1)
          clear
          echo "🚀 [INFO] Running Contrabass 3.0.4 Test with Auto Token Management..."
          
          source ./common/env.sh
          # 토큰 데몬을 공급자/프로젝트/이미지 선택 전에 먼저 시작 (선택 단계에서 유효한 토큰 사용)
          echo "🔄 [TOKEN] Starting automatic token management..."
          start_contrabass_token_daemon
          source ./common/env.sh
          # 1) 새로 입력 후 [1] 새로운 설정 적용 선택 시에만 공급자/프로젝트/이미지 선택. [2] 기존 설정 유지 또는 2) 기존 설정 사용이면 건너뛰고 Create/Delete 화면으로 직행
          if [[ "$env_setup_choice" == "1" && $input_result -eq 0 ]]; then
            ENV_FILE="./common/env.sh"
            _write_env_var() {
              local name="$1" val="$2"
              [[ -z "$val" ]] && return 0
              if grep -q "^export ${name}=" "$ENV_FILE" 2>/dev/null; then
                if [[ "$(uname -s)" == "Darwin" ]]; then
                  sed -i '' "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
                else
                  sed -i "s|^export ${name}=.*|export ${name}=\"${val}\"|" "$ENV_FILE" 2>/dev/null || true
                fi
              else
                echo "export ${name}=\"${val}\"" >> "$ENV_FILE"
              fi
              source "$ENV_FILE"
            }
            source ./contrabass_3.0.4/cb_select_provider.sh
            source ./contrabass_3.0.4/cb_select_project.sh
            source ./contrabass_3.0.4/cb_select_image.sh
            source ./contrabass_3.0.4/cb_apply_unlimited_quota.sh
            echo ""
            echo "📌 1/3 공급자 선택 (선택한 값은 env.sh에 즉시 저장됩니다)"
            select_contrabass_provider
            pvr=$?
            if [[ $pvr -eq 2 ]]; then
              continue
            fi
            if [[ $pvr -ne 0 ]]; then
              echo "❌ 공급자 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var PROVIDER_ID "$PROVIDER_ID"
            _write_env_var BF_PROVIDER_ID "$PROVIDER_ID"
            echo "→ env.sh에 PROVIDER_ID, BF_PROVIDER_ID 반영됨"
            echo ""
            echo "📌 2/3 프로젝트 선택"
            select_contrabass_project
            prc=$?
            if [[ $prc -eq 2 ]]; then
              read -rp "Press Enter to continue..." _
              continue
            fi
            if [[ $prc -ne 0 ]]; then
              echo "❌ 프로젝트 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var PROJECT_ID "$PROJECT_ID"
            echo "→ env.sh에 PROJECT_ID 반영됨"
            echo ""
            source ./common/env.sh
            prompt_apply_unlimited_quota_optional
            echo ""
            echo "📌 3/3 이미지 선택"
            if ! select_contrabass_image; then
              rc=$?
              if [[ $rc -eq 2 ]]; then
                read -rp "Press Enter to continue..." _
                continue
              fi
              echo "❌ 이미지 선택이 필요합니다."
              read -rp "Press Enter to continue..." _
              continue
            fi
            _write_env_var IMAGE_ID "$IMAGE_ID"
            echo "→ env.sh에 IMAGE_ID 반영됨"
            echo ""
          fi
          # 토큰 데몬은 이미 선택 단계 전에 시작됨 (유효한 토큰 사용)
          source ./common/env.sh
          
          # Contrabass 3.0.4 실행
          cd contrabass_3.0.4
          # contrabass_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
          source ../common/env.sh
          while true; do
            contrabass_main
            rc=$?
            case "$rc" in
              0) continue ;;   # Back to Select Env
              1|2) break ;;    # Back to MAIN MENU
            esac
          done
          cd ..
          
          # 토큰 데몬 자동 중지
          echo "🛑 [TOKEN] Stopping token daemon..."
          source ./common/env.sh
          stop_contrabass_token_daemon
          ;;
        2)
          clear
          echo "🚀 [INFO] Running BF 3.0.4.23 Test with Auto Token Management..."
          
          # 토큰 데몬 자동 시작
          echo "🔄 [TOKEN] Starting automatic token management..."
          source ./common/env.sh
          start_bf_token_daemon
          # 토큰 발급 후 env.sh 다시 로드 (업데이트된 ACCESS_TOKEN 반영)
          source ./common/env.sh
          
          # BF 3.0.4.23 실행
          cd BF_3.0.4.23
          # bf_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
          source ../common/env.sh
          while true; do
            bf_main
            rc=$?
            case "$rc" in
              0) break ;;    # Back to MAIN MENU
              *) break ;;
            esac
          done
          cd ..
          
          # 토큰 데몬 자동 중지
          echo "🛑 [TOKEN] Stopping token daemon..."
          source ./common/env.sh
          stop_bf_token_daemon
          ;;
        3)
          clear
          echo "🚀 [INFO] Running Ceph SDS+ Test with Auto Token Management..."
          
          if [[ ! -f "./ceph_sds_plus/ceph_main.sh" ]]; then
            echo "❌ Ceph SDS+ 모듈이 없습니다."
            read -rp "Press Enter to continue..." _
            continue
          fi
          
          source ./common/env.sh
          # Ceph: 1) 새로 입력 시에는 이미 메뉴에서 공급자 선택함. 2) 기존 설정 사용 시 CEPH_PROVIDER_ID 필요
          if [[ "$env_setup_choice" == "2" ]] && [[ -z "${CEPH_PROVIDER_ID:-}" ]]; then
            echo ""
            echo "❌ CEPH_PROVIDER_ID가 설정되지 않았습니다."
            echo "   1) 환경변수 설정 (새로 입력)을 선택한 뒤 공급자를 선택해주세요."
            echo ""
            read -rp "Press Enter to continue..." _
            continue
          fi
          # 토큰 데몬 자동 시작
          echo "🔄 [TOKEN] Starting automatic token management..."
          source ./common/env.sh
          # Ceph 전용 토큰 데몬 시작 (CEPH_DOMAIN 사용)
          cd ceph_sds_plus
          start_ceph_token_daemon
          # 토큰 발급 후 env.sh 다시 로드 (업데이트된 ACCESS_TOKEN 반영)
          source ../common/env.sh
          cd ..
          
          # Ceph SDS+ 실행
          cd ceph_sds_plus
          # ceph_main 호출 전 env.sh 다시 로드 (최신 토큰 반영)
          source ../common/env.sh
          while true; do
            ceph_main
            rc=$?
            case "$rc" in
              0) continue ;;   # Back to Select Env
              1|2) break ;;    # Back to MAIN MENU
            esac
          done
          cd ..
          
          # 토큰 데몬 자동 중지
          echo "🛑 [TOKEN] Stopping token daemon..."
          cd ceph_sds_plus
          source ../common/env.sh
          stop_ceph_token_daemon
          cd ..
          ;;
      esac
    fi
  done
done
