#!/bin/bash
# common_check.sh 환경 검사 관련

check_jq() {
  # 📌 JQ_PATH 환경변수 사용 (설정되지 않은 경우 기본값 'jq')
  local jq_cmd="${JQ_PATH:-jq}"
  
  # 📌 jq 실행 가능 여부 확인
  if [[ "$jq_cmd" == "./jq-win64.exe" ]]; then
    # Windows jq 바이너리인 경우 파일 존재 여부 확인
    if [[ ! -f "$jq_cmd" ]]; then
      echo "❌ [ERROR] jq-win64.exe 파일이 없습니다."
      return 1
    fi
    # 실행 권한 부여
    chmod +x "$jq_cmd"
  else
    # 시스템 jq인 경우 PATH에서 찾기
    if ! command -v "$jq_cmd" &> /dev/null; then
      # 시스템 jq가 없으면 프로젝트 jq 바이너리 시도
      if [[ -f "./jq" ]]; then
        echo "⚠️  시스템 jq가 없습니다. 프로젝트 jq 바이너리를 사용합니다."
        jq_cmd="./jq"
        # 실행 권한 부여
        chmod +x "$jq_cmd"
      else
        echo "❌ [ERROR] '$jq_cmd' is not installed and not found in PATH."
        echo "❌ [ERROR] 프로젝트 jq 바이너리도 없습니다."
        echo "🔧 How to resolve:"
        echo "    ① Install jq system-wide:"
        echo "       macOS: brew install jq"
        echo "       Ubuntu/Debian: sudo apt install -y jq"
        echo "       CentOS/RHEL: sudo yum install -y jq"
        echo "    ② 또는 프로젝트 폴더에 jq 바이너리 파일을 복사"
        return 1
      fi
    fi
  fi

  # ✅ jq 사용 가능
  echo "✅ 'jq' detected at: $jq_cmd"
  echo "📦 Version: $($jq_cmd --version)"
  echo ""
  return 0
}

check_curl() {
  # 📌 CURL_PATH 환경변수 사용 (설정되지 않은 경우 기본값 'curl')
  local curl_cmd="${CURL_PATH:-curl}"
  
  # 📌 curl 실행 가능 여부 확인
  if ! command -v "$curl_cmd" &> /dev/null; then
    # 시스템 curl이 없으면 프로젝트 curl 바이너리 시도
    if [[ -f "./curl-linux-x86_64" ]]; then
      echo "⚠️  시스템 curl이 없습니다. 프로젝트 curl 바이너리를 사용합니다."
      curl_cmd="./curl-linux-x86_64"
      # 실행 권한 부여
      chmod +x "$curl_cmd"
    else
      echo "❌ [ERROR] '$curl_cmd' is not installed and not found in PATH."
      echo "❌ [ERROR] 프로젝트 curl 바이너리도 없습니다."
      echo "🔧 How to resolve:"
      echo "    ① Install curl system-wide:"
      echo "       macOS: brew install curl"
      echo "       Ubuntu/Debian: sudo apt install -y curl"
      echo "       CentOS/RHEL: sudo yum install -y curl"
      echo "    ② 또는 프로젝트 폴더에 curl 바이너리 파일을 복사"
      return 1
    fi
  fi

  # ✅ curl 사용 가능
  echo "✅ 'curl' detected at: $curl_cmd"
  echo "📦 Version: $($curl_cmd --version | head -n1)"
  echo ""
  return 0
}

# 상태 표시 함수들
check_curl_status() {
  local curl_cmd="${CURL_PATH:-curl}"
  if command -v "$curl_cmd" &> /dev/null; then
    echo "     ✅ curl: $($curl_cmd --version | head -n1 | cut -d' ' -f1-2)"
  elif [[ -f "./curl-linux-x86_64" ]]; then
    echo "     ✅ curl: 프로젝트 바이너리 사용"
  else
    echo "     ❌ curl: 설치되지 않음"
  fi
}

check_jq_status() {
  local jq_cmd="${JQ_PATH:-jq}"
  if command -v "$jq_cmd" &> /dev/null; then
    echo "     ✅ jq: $($jq_cmd --version)"
  elif [[ -f "./jq" ]]; then
    echo "     ✅ jq: 프로젝트 바이너리 사용"
  else
    echo "     ❌ jq: 설치되지 않음"
  fi
}

# JSON 파싱 함수 (jq만 지원)
safe_parse_json() {
  local filter="$1"
  local input="$2"
  local result

  # jq 파싱 시도 (JQ_PATH 환경변수 사용)
  local jq_cmd="${JQ_PATH:-jq}"
  result=$($jq_cmd -r "$filter" <<<"$input" 2>/dev/null)

  # 결과 유효성 검사
  if [[ -z "$result" || "$result" == "null" ]]; then
    return 1
  else
    echo "$result"
    return 0
  fi
}
