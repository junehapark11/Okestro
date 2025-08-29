#!/bin/bash

# ============================================
# 🔖 Script Metadata
# ============================================
SCRIPT_VERSION="1.0.0"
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

# 공통 UI 헤더 출력 함수
print_header() {
  local menu_path="$1"

  echo ""
  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  $(icon wrench) CONTRABASS 3.0.4 AUTOMATION"
  echo ""
  echo "  $(icon version) Script Version : $SCRIPT_VERSION"
  echo "  $(icon author) Written by     : $AUTHOR_TEAM"
  echo "  $(icon location) Location       : $menu_path"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""
}