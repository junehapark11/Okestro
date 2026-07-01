#!/usr/bin/env bash
# Contrabass/CEPH 환경 설정 위저드 — 입력·수동 편집 가이드 문구 (env_setup.sh·main.sh에서 source)

# 환경변수별 입력 가이드 문구 출력
print_env_var_guide() {
  local var="$1"
  case "$var" in
    "DOMAIN")
      echo "   ℹ️  DOMAIN 설정 가이드"
      echo "      • 웹 포털(콘솔)에 접속할 때 사용하는 도메인 주소를 입력"
      echo "      • 포털 기본 주소만 입력해도 자동 보정됨 (BF_DOMAIN·CEPH_DOMAIN 자동 파생)"
      echo "      • 예시: https://tst.console.bf.okestro.cloud"
      ;;
    "USER_ID")
      echo "   ℹ️  USER_ID 설정 가이드:"
      echo "      • 웹 포털 로그인에 사용하는 사용자 ID를 그대로 입력"
      ;;
    "PASSWORD_BASE64")
      echo "   ℹ️  PASSWORD_BASE64 설정 가이드"
      echo "      • 웹 포털에서 개발자 도구(F12)를 연 상태로 로그인"
      echo "      • Network 탭에서 로그인 요청(issue, session 등)을 선택"
      echo "      • Payload의 BASE64 인코딩된 password 값을 그대로 입력"
      ;;
    "AUTH_COOKIE")
      echo "   ℹ️  AUTH_COOKIE 설정 가이드"
      echo "      • 웹 포털 로그인 후 개발자 도구(F12) 실행"
      echo "      • Network 탭에서 로그인 후 호출된 API 요청을 선택"
      echo "      • Headers > Request Headers에서 Cookie 값을 확인"
      echo "      • _oauth2_proxy= 로 시작하는 전체 값을 그대로 입력"
      echo "      • 예시: _oauth2_proxy=X29hdXRoMl...(중략)..._De4HNTaj1RXfe3aZWk="
      ;;
  esac
}

# env.sh 수동 편집([3]) 위저드 가이드 출력
_cb_print_env_manual_edit_guides() {
  echo "env.sh 파일을 직접 편집하여 환경변수를 수정합니다."
  echo ""
  echo "권장:"
  echo " • DOMAIN, 인증 정보는 [1] 연결/인증 설정을 이용하세요."
  echo " • PROVIDER, PROJECT, IMAGE, VOLUME TYPE은 [2] 테스트 환경 설정을 이용하세요."
  echo " • PREFIX, JQ_PATH 등 그 외 환경변수만 이 화면에서 수정하세요."
}

# Prefix 입력 위저드 가이드 출력
_cb_print_res_prefix_guides() {
  echo "   ℹ️  Prefix 설정 가이드"
  echo "      • 테스트 수행 시 생성되는 리소스 이름 앞에 붙는 값을 설정합니다."
  echo "      • 테스트 리소스를 쉽게 식별할 수 있도록 고유한 값을 사용하는 것을 권장합니다."
  echo "      • 예시: bqa, bqa305, oke306"
  echo ""
  if declare -F ui_divider &>/dev/null; then
    ui_divider thin
  fi
  echo ""
}
