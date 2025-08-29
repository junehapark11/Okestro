#!/bin/bash

# Contrabass 3.0.4 Automation Script
# 현재 스크립트의 디렉토리로 이동
cd "$(dirname "${BASH_SOURCE[0]}")"

source ./common/common_ui.sh
source ./common/common_check.sh
check_jq

# Contrabass 3.0.4 함수 불러오기
source ./contrabass_3.0.4/cb_main.sh

while true; do
  clear
  print_header "CONTRABASS 3.0.4 AUTOMATION"

  cat <<EOF
----------------------------------------------------------------------
CONTRABASS 3.0.4 AUTOMATION MENU >

 1) CONTRABASS 3.0.4
 0) Exit TEST
----------------------------------------------------------------------
EOF

  read -rp "Select> " main_choice
  case "$main_choice" in
    1)
      cd contrabass_3.0.4
      while true; do
        contrabass_main
        rc=$?
        case "$rc" in
          0) continue ;;   # Back to Select Env
          1|2) break ;;    # Back to MAIN MENU
        esac
      done
      cd ..
      ;;
    0)
      echo "🔚 Exiting Test"
      break
      ;;
    *)
      echo "❌ Invalid input."
      sleep 1
      ;;
  esac
done
