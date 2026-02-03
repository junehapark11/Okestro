#!/bin/bash

# ============================================
# 🔖 Script Metadata
# ============================================
SCRIPT_VERSION="3.1"
AUTHOR_TEAM="BQA Team"
# ============================================

# ============================================
# 🧩 Terminal Icon Fallback Support
# ============================================
USE_ICONS=true
if [[ "$TERM" == "dumb" || "$LANG" != *UTF-8* ]]; then
  USE_ICONS=false
fi

icon() {
  local name="$1"
  if [ "$USE_ICONS" = true ]; then
    case "$name" in
      wrench)    echo "🔧" ;;
      version)   echo "🔖" ;;
      author)    echo "🛠️" ;;
      location)  echo "📍" ;;
      keypair)   echo "🔐" ;;
      success)   echo "✅" ;;
      error)     echo "❌" ;;
      info)      echo "ℹ️" ;;
      time)      echo "🕒" ;;
      *)         echo "" ;;
    esac
  else
    case "$name" in
      wrench)    echo "*" ;;
      version)   echo "v" ;;
      author)    echo "@" ;;
      location)  echo ">" ;;
      keypair)   echo "#" ;;
      success)   echo "✔" ;;
      error)     echo "!" ;;
      info)      echo "i" ;;
      time)      echo "~" ;;
      *)         echo "" ;;
    esac
  fi
}
# ================================

# ============================================
# 📝 Session-based Logging Functions
# ============================================

# 세션별 로그 디렉토리 생성
create_session_log_dir() {
  local session_type="$1"  # create, delete, preconditions, etc.
  local timestamp=$(date +"%Y-%m-%d_%H-%M-%S")
  local session_dir="logs/sessions/${timestamp}_${session_type}"
  
  mkdir -p "$session_dir"
  echo "$session_dir"
}

# 세션 로그 파일 경로 설정
set_session_log_file() {
  local session_dir="$1"
  local script_name="$2"
  echo "${session_dir}/${script_name}.log"
}

# 세션 시작 로그 기록
log_session_start() {
  local session_dir="$1"
  local session_type="$2"
  local timestamp=$(date +"%Y-%m-%d %H:%M:%S")
  
  echo "===========================================" >> "${session_dir}/session.log"
  echo "🚀 Session Started: ${session_type}" >> "${session_dir}/session.log"
  echo "📅 Timestamp: ${timestamp}" >> "${session_dir}/session.log"
  echo "📁 Session Directory: ${session_dir}" >> "${session_dir}/session.log"
  echo "===========================================" >> "${session_dir}/session.log"
  echo ""
}

# 세션 종료 로그 기록
log_session_end() {
  local session_dir="$1"
  local session_type="$2"
  local timestamp=$(date +"%Y-%m-%d %H:%M:%S")
  
  echo "" >> "${session_dir}/session.log"
  echo "===========================================" >> "${session_dir}/session.log"
  echo "🏁 Session Ended: ${session_type}" >> "${session_dir}/session.log"
  echo "📅 Timestamp: ${timestamp}" >> "${session_dir}/session.log"
  echo "===========================================" >> "${session_dir}/session.log"
}

# 공통 UI 헤더 출력 함수
print_header() {
  local menu_path="$1"

  echo ""
  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  $(icon wrench) CONTRABASS sds+ 3.0.4 AUTOMATION"
  echo ""
  echo "  $(icon version) Script Version : $SCRIPT_VERSION"
  echo "  $(icon author) Written by     : $AUTHOR_TEAM"
  echo "  $(icon location) Location       : $menu_path"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""
}