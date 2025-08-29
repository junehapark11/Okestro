#!/bin/bash
# common_check.sh 환경 검사 관련

check_jq() {
  # 📌 이 common_check.sh의 부모 디렉토리 (즉, main.sh가 있는 디렉토리)
  local ROOT_DIR
  ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

  # 📌 jq가 존재할 수 있는 디렉토리를 PATH에 포함시킴
  export PATH="$ROOT_DIR:$PATH"

  # 📌 jq 설치 여부 및 실행 가능 여부 확인
  if ! command -v jq &> /dev/null; then
    echo "❌ [ERROR] 'jq' is not installed and the executable is not found in the expected directory."
    echo "🔧 How to resolve:"
    echo "    ① Place the 'jq' executable in the same directory as 'main.sh'."
    echo "    ② Or install it system-wide:"
    echo "       Ubuntu/Debian: sudo apt install -y jq"
    echo "       CentOS/RHEL:   sudo yum install -y jq"
    return 1
  fi

  # ✅ jq 사용 가능
  echo "✅ 'jq' detected at: $(command -v jq)"
  echo "📦 Version: $(jq --version)"
  echo ""
  echo "⏳ 잠시 후 메뉴로 이동합니다..."
  sleep 1
  return 0
}