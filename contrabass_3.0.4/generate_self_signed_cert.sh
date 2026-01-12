#!/bin/bash
# 자체 서명 SSL 인증서 생성 스크립트
# 웹 콘솔 "직접 입력" 탭에서 사용할 인증서와 개인키 생성

# 인증서 정보 설정
CERT_NAME="${1:-test-cert-$(date +%Y%m%d)}"
VALIDITY_DAYS="${2:-365}"  # 기본 1년
DOMAIN="${3:-localhost}"

echo "=========================================="
echo "자체 서명 SSL 인증서 생성"
echo "=========================================="
echo "인증서 이름: $CERT_NAME"
echo "유효 기간: $VALIDITY_DAYS 일"
echo "도메인: $DOMAIN"
echo ""

# 임시 디렉토리 생성
TMP_DIR=$(mktemp -d)
cd "$TMP_DIR"

# 1. 개인키 생성 (2048비트)
echo "1. 개인키 생성 중..."
openssl genrsa -out private.key 2048
if [ $? -ne 0 ]; then
    echo "❌ 개인키 생성 실패"
    exit 1
fi
echo "✅ 개인키 생성 완료"
echo ""

# 2. 인증서 서명 요청(CSR) 생성
echo "2. 인증서 서명 요청(CSR) 생성 중..."
openssl req -new -key private.key -out cert.csr -subj "/C=KR/ST=Seoul/L=Seoul/O=Test/OU=Test/CN=$DOMAIN"
if [ $? -ne 0 ]; then
    echo "❌ CSR 생성 실패"
    exit 1
fi
echo "✅ CSR 생성 완료"
echo ""

# 3. 자체 서명 인증서 생성
echo "3. 자체 서명 인증서 생성 중..."
openssl x509 -req -days "$VALIDITY_DAYS" -in cert.csr -signkey private.key -out cert.crt
if [ $? -ne 0 ]; then
    echo "❌ 인증서 생성 실패"
    exit 1
fi
echo "✅ 인증서 생성 완료"
echo ""

# 4. 인증서 만료일 확인
EXPIRY_DATE=$(openssl x509 -in cert.crt -noout -enddate | cut -d= -f2)
echo "=========================================="
echo "생성 완료"
echo "=========================================="
echo "인증서 만료일: $EXPIRY_DATE"
echo ""

# 5. 웹 콘솔에 입력할 내용 출력
echo "=========================================="
echo "웹 콘솔 '직접 입력' 탭에 입력할 내용"
echo "=========================================="
echo ""
echo "--- Payload 데이터 (전체 복사) ---"
echo ""
# 인증서와 개인키를 순서대로 출력 (PKCS#12 형식이 아닌 PEM 형식)
cat cert.crt
echo ""
cat private.key
echo ""
echo "--- Payload 데이터 끝 ---"
echo ""
echo "=========================================="
echo "사용 방법:"
echo "1. 위의 'Payload 데이터' 전체를 복사 (인증서 + 개인키)"
echo "2. 웹 콘솔 '직접 입력' 탭 선택"
echo "3. 이름 입력: $CERT_NAME"
echo "4. 만료 일시 입력: $EXPIRY_DATE"
echo "5. 'Payload 데이터' 필드에 복사한 내용 붙여넣기"
echo "6. '확인' 버튼 클릭"
echo "=========================================="
echo ""
echo "참고: 인증서와 개인키가 함께 포함된 Payload 데이터입니다."
echo ""

# 임시 파일 정리
cd - > /dev/null
rm -rf "$TMP_DIR"

