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
      echo "❌ [ERROR] '$jq_cmd' is not installed and not found in PATH."
      echo "🔧 How to resolve:"
      echo "    ① Install jq system-wide:"
      echo "       macOS: brew install jq"
      echo "       Ubuntu/Debian: sudo apt install -y jq"
      echo "       CentOS/RHEL: sudo yum install -y jq"
      return 1
    fi
  fi

  # ✅ jq 사용 가능
  echo "✅ 'jq' detected at: $jq_cmd"
  echo "📦 Version: $($jq_cmd --version)"
  echo ""
  return 0
}

# 통합 JSON 파싱 함수 (jq 또는 Python 지원)
safe_parse_json() {
  local filter="$1"
  local input="$2"
  local result

  # JSON_PARSER 환경변수가 설정되지 않은 경우 기본값으로 jq 사용
  local parser="${JSON_PARSER:-jq}"

  case "$parser" in
    "jq")
      # jq 파싱 시도 (JQ_PATH 환경변수 사용)
      local jq_cmd="${JQ_PATH:-jq}"
      result=$($jq_cmd -r "$filter" <<<"$input" 2>/dev/null)
      ;;
    "python")
      # Python 파싱 시도
      # jq 필터를 Python 표현식으로 변환
      local python_filter
      python_filter=$(convert_jq_to_python "$filter")
      
      # python3 우선, 없으면 python 사용
      local python_cmd
      if command -v python3 &> /dev/null; then
        python_cmd="python3"
      elif command -v python &> /dev/null; then
        python_cmd="python"
      else
        echo "❌ Python이 설치되지 않았습니다." >&2
        return 1
      fi
      
      result=$(echo "$input" | $python_cmd -c "
import json, sys
try:
    data = json.load(sys.stdin)
    result = eval('data$python_filter')
    if result is None:
        sys.exit(1)
    print(result)
except:
    sys.exit(1)
" 2>/dev/null)
      ;;
    *)
      echo "❌ Unsupported JSON parser: $parser" >&2
      return 1
      ;;
  esac

  # 결과 유효성 검사
  if [[ -z "$result" || "$result" == "null" ]]; then
    return 1
  else
    echo "$result"
    return 0
  fi
}

# jq 필터를 Python 표현식으로 변환하는 헬퍼 함수
convert_jq_to_python() {
  local jq_filter="$1"
  local python_expr=""

  # 간단한 변환 (기본적인 경우들)
  case "$jq_filter" in
    ".data.id")
      python_expr="[\"data\"][\"id\"]"
      ;;
    ".data.volumeType.id")
      python_expr="[\"data\"][\"volumeType\"][\"id\"]"
      ;;
    ".data.flavor.id")
      python_expr="[\"data\"][\"flavor\"][\"id\"]"
      ;;
    ".data.securityGroup.id")
      python_expr="[\"data\"][\"securityGroup\"][\"id\"]"
      ;;
    ".data.server.id")
      python_expr="[\"data\"][\"server\"][\"id\"]"
      ;;
    ".data.server.name")
      python_expr="[\"data\"][\"server\"][\"name\"]"
      ;;
    ".data.router.id")
      python_expr="[\"data\"][\"router\"][\"id\"]"
      ;;
    ".data.volume.id")
      python_expr="[\"data\"][\"volume\"][\"id\"]"
      ;;
    ".data.backup.id")
      python_expr="[\"data\"][\"backup\"][\"id\"]"
      ;;
    ".returnCode")
      python_expr="[\"returnCode\"]"
      ;;
    ".returnMessage")
      python_expr="[\"returnMessage\"]"
      ;;
    ".data.successCount")
      python_expr="[\"data\"][\"successCount\"]"
      ;;
    ".data.failedCount")
      python_expr="[\"data\"][\"failedCount\"]"
      ;;
    ".data.server.status")
      python_expr="[\"data\"][\"server\"][\"status\"]"
      ;;
    ".data.server.osExtSrvAttrHost")
      python_expr="[\"data\"][\"server\"][\"osExtSrvAttrHost\"]"
      ;;
    ".data.server.osExtendedVolumesVolumesAttached[0].id")
      python_expr="[\"data\"][\"server\"][\"osExtendedVolumesVolumesAttached\"][0][\"id\"]"
      ;;
    ".data.volume.status")
      python_expr="[\"data\"][\"volume\"][\"status\"]"
      ;;
    *)
      # 기본적으로 jq 필터를 Python 표현식으로 변환 시도
      python_expr=$(echo "$jq_filter" | sed 's/^\.//' | sed 's/\./\"][\"/g' | sed 's/^/[\"/' | sed 's/$/\"]/')
      ;;
  esac

  echo "$python_expr"
}