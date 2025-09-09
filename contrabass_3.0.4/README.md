# 🎯 Contrabass 3.0.4 Automation Script

> **제품 버전**: Contrabass 3.0.4  
> **스크립트 버전**: v1.0.3  
> **목적**: Contrabass 3.0.4 테스트 자동화 (모듈화 버전)

## 📚 목차

- [개요](#개요)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [주요 기능](#주요-기능)
- [모듈화된 리소스 생성](#모듈화된-리소스-생성)
- [리소스 삭제](#리소스-삭제)
- [로그 관리](#로그-관리)
- [사전 준비 사항](#사전-준비-사항)
- [문제 해결 가이드](#문제-해결-가이드)
- [변경 이력](#변경-이력)

---

## 🎯 개요

Contrabass 3.0.4 서비스 설치 후 QA api 자동화 테스트 도구입니다.  
**모듈화된 구조**로 각 OpenStack 서비스별 리소스 생성을 독립적으로 관리할 수 있습니다.

---

## 📁 프로젝트 구조

```
contrabass-3.0.4-automation/
├── main.sh                     # 전체 실행 진입점
├── common/                     # 공통 기능 모듈
│   ├── common_check.sh         # 환경 확인 (jq 등)
│   └── common_ui.sh            # UI 및 출력
├── contrabass_3.0.4/           # Contrabass 3.0.4 모듈
│   ├── env.sh                  # 환경변수 설정
│   ├── env.sh.template         # 환경변수 템플릿
│   ├── cb_common.sh            # 공통 함수 (인증 처리)
│   ├── cb_main.sh              # 메뉴 인터페이스
│   ├── cb_1_create.sh          # 리소스 생성 메뉴 허브
│   ├── cb_create_preconditions.sh  # 사전조건 리소스 생성
│   ├── cb_create_nova.sh       # Nova 리소스 생성
│   ├── cb_create_cinder.sh     # Cinder 리소스 생성
│   ├── cb_create_neutron.sh    # Neutron 리소스 생성
│   ├── cb_create_keystone.sh   # Keystone 리소스 생성
│   ├── cb_create_swift.sh      # Swift 리소스 생성
│   ├── cb_create_octavia.sh    # Octavia 리소스 생성
│   ├── cb_2_delete.sh          # 리소스 삭제 (최적화)
│   ├── cb_3_delete_all.sh      # 전체 삭제
│   ├── ids.env                 # 생성된 리소스 ID 저장
│   └── README.md               # Contrabass 문서
├── logs/                       # 로그 디렉토리
├── jq                          # jq 유틸리티
└── README.md                   # 이 파일
```

---

## ⚙️ 환경 설정

테스트 환경에서는 `contrabass_3.0.4/env.sh` 파일 내 필수 변수들을 반드시 설정해야 합니다.

### 환경 설정 방법
```bash
# 환경 파일 작성
cp contrabass_3.0.4/env.sh.template contrabass_3.0.4/env.sh    # env.sh.template을 env.sh로 복사
vim contrabass_3.0.4/env.sh                                     # 해당 파일에서 환경별 확인된 변수 값 설정

# 필수 변수
DOMAIN="https://304test.console.cmp.okestro.cloud/v1/contrabass/admin"
COOKIE_HEADER="_oauth2_proxy=..."  # 최신 쿠키 값
PROJECT_ID="549c3e5a9fad48b8bcca3755ebc17cfe"        # 테스트 프로젝트 ID
IMAGE_ID="0b1ba322-04b2-4217-901f-279b50f09947"      # 인스턴스 생성 시 사용할 이미지 ID
PROVIDER_ID="your-provider-id"                        # 프로바이더 ID
```

**환경 모드 설정 (Auth / Noauth):**
- 🔐 **Auth**: 인증 필요 (OAuth 쿠키) - 실제 테스트 환경
- 🧪 **Noauth**: 로컬 테스트용 (인증 우회) - 개발/디버깅용

---

## 🖥️ 실행 방법

```bash
# 실행 권한 부여 및 시작
chmod +x main.sh
./main.sh
```

스크립트는 `main.sh`를 통해 실행되며, 메인 메뉴에서 Contrabass 3.0.4 TEST를 선택해 진입합니다.

---

## 🛠️ 주요 기능

```bash
CONTRABASS 3.0.4 AUTOMATION MENU >
 1) CONTRABASS 3.0.4 TEST
 0) Exit TEST
```

**Contrabass 3.0.4 메뉴:**
```bash
1. Create Resources     # 모듈화된 리소스 생성
2. Delete Resources     # 최적화된 리소스 삭제
3. Delete All Resources # 모든 리소스 세트 삭제
4. Clear ids.env        # ID 기록 초기화
0. Exit                 # 종료
```

---

## 📦 모듈화된 리소스 생성

### 🔧 Create Resources 메뉴
```bash
1) 사전조건 (Prerequisites)
2) Nova
3) Cinder
4) Neutron
5) Keystone
6) Swift
7) Octavia
0) Back
```

### 🎯 각 모듈별 생성 리소스

#### **1. 사전조건 (Prerequisites)**
- **Volume Type**: Multi-attach 지원
- **Keypair**: SSH 키페어
- **Flavor**: 기본 인스턴스 타입
- **Migration Flavor**: 마이그레이션용 인스턴스 타입
- **DHCP Network/Subnet**: 자동 IP 할당 네트워크
- **STATIC Network/Subnet**: 수동 IP 할당 네트워크
- **Security Group**: 기본 보안 그룹 (TCP 80 허용)
- **Router**: 네트워크 라우터
- **Static Port**: 고정 IP 포트
- **Volume Group Type**: 볼륨 그룹 타입
- **Volume Group**: 볼륨 그룹

#### **2. Nova** ✅
- **Instance 1 (DHCP)**: DHCP 네트워크를 사용한 인스턴스 생성
- **Instance 2 (STATIC)**: STATIC 네트워크와 포트를 사용한 인스턴스 생성
- **Instance 상세조회**: 각 인스턴스의 상태 및 정보 확인
- **Instance 목록 조회**: 최근 10개 인스턴스 목록 확인
- **웹콘솔 생성**: VNC 프로토콜을 사용한 원격 접근
- **Instance 사양 변경**: 마이그레이션 플레이버로 리사이즈
- **네트워크 추가**: 인스턴스에 추가 네트워크 연결
- **Instance 스냅샷**: 인스턴스 스냅샷 생성 및 스냅샷으로부터 인스턴스 생성
- **Instance 3 (NONSTOP)**: 무중단 인스턴스 생성 및 무중단 리사이즈 테스트
- **볼륨 스냅샷 조회**: 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회
- **배치 그룹 기능**:
  - **호스트 개수 조회**: 컴퓨트 호스트 개수 확인
  - **배치 그룹 생성**: Anti-affinity 정책을 가진 서버 그룹 생성
  - **배치 인스턴스 생성**: 호스트 개수+1 개의 인스턴스를 배치 그룹에 생성
  - **Anti-affinity 정책 검증**: 마지막 인스턴스가 ERROR 상태가 되는지 확인
- **ACTIVE 상태 대기**: 모든 인스턴스가 완전히 준비될 때까지 대기 (90초)

#### **3. Cinder** ✅
- **QoS 관리**:
  - **볼륨 QoS 생성**: QoS specs 생성 (read_iops_sec=100, write_iops_sec=100)
  - **QoS 메타데이터 추가**: QoS에 성능 제한 설정 추가
  - **QoS 볼륨 타입 생성**: QoS가 적용된 볼륨 타입 생성
  - **볼륨 타입과 QoS 연결**: 볼륨 타입에 QoS 정책 연결
- **공유 볼륨 테스트**:
  - **공유 가능 볼륨 타입**: Multi-attach 지원 볼륨 타입 생성
  - **공유 볼륨 생성**: 인스턴스 연결용 공유 볼륨 생성
  - **공유 호스트 1/2**: 공유 볼륨을 연결할 두 개의 인스턴스 생성
  - **볼륨 연결**: 동일 볼륨을 두 인스턴스에 동시 연결 테스트
- **볼륨 스냅샷 테스트**:
  - **스냅샷 소스 인스턴스**: 볼륨 스냅샷 생성을 위한 인스턴스
  - **볼륨 스냅샷 생성**: 인스턴스 볼륨의 스냅샷 생성
  - **스냅샷 인스턴스**: 볼륨 스냅샷으로부터 새 인스턴스 생성
- **QoS 볼륨 테스트**:
  - **QoS 볼륨 생성**: QoS specs이 적용된 볼륨 생성
  - **QoS 테스트 호스트**: QoS 볼륨을 연결할 인스턴스 생성
  - **QoS 볼륨 연결**: QoS 볼륨을 인스턴스에 연결하여 성능 제한 테스트
- **상태 대기**: 모든 인스턴스와 볼륨이 완전히 준비될 때까지 대기

#### **4. Neutron**
- **Router Interface**: 라우터 인터페이스 연결

#### **5. Keystone** ⚠️
- **미구현**: 향후 개발 예정

#### **6. Swift** ⚠️
- **미구현**: 향후 개발 예정

#### **7. Octavia** ⚠️
- **미구현**: 향후 개발 예정

---

## 🗑️ 리소스 삭제

### 🔄 최적화된 삭제 순서
의존성을 고려한 삭제 순서로 리소스 충돌을 방지합니다:

#### **Nova 리소스 삭제 순서:**
```bash
1. Instance 1 삭제 (DHCP)
2. Instance 2 삭제 (STATIC)
3. Instance 3 삭제 (NONSTOP)
4. 스냅샷 인스턴스 삭제
5. 배치 그룹 인스턴스들 삭제 (ERROR 상태 포함)
6. 인스턴스 스냅샷 삭제
7. 인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제
8. Instance 1 볼륨 삭제
9. 배치 그룹 삭제
```

#### **사전조건 리소스 삭제 순서:**
```bash
1. Volume Group 삭제
2. Volume Group Type 삭제
3. VolumeType 삭제
4. Keypair 삭제
5. Flavor 삭제
6. Migration Flavor 삭제
7. Non-Stop Flavor 삭제
8. STATIC Port 삭제
9. 추가 STATIC Port 삭제
10. Router STATIC Interface 제거
11. Router DHCP Interface 제거
12. Router 삭제
13. DHCP Subnet 삭제
14. STATIC Subnet 삭제
15. DHCP Network 삭제
16. STATIC Network 삭제
17. Security Group 삭제
```

#### **Cinder 리소스 삭제 순서:**
```bash
1. Cinder 볼륨 스냅샷 인스턴스 삭제
2. Cinder 볼륨 스냅샷 삭제
3. QoS 인스턴스 삭제
4. Cinder 인스턴스 2 삭제 (공유 호스트 2)
5. Cinder 인스턴스 1 삭제 (공유 호스트 1)
6. Cinder 인스턴스 삭제 (스냅샷 소스)
7. QoS 볼륨 삭제
8. 공유 가능 볼륨 삭제 (인스턴스 연결용)
9. Cinder QoS 볼륨 타입 삭제
10. Cinder 공유 가능 볼륨 타입 삭제
11. Cinder 볼륨 QoS 삭제
```

### 📊 삭제 통계
- **Total**: 시도한 리소스 총 개수
- **Passed**: 성공한 리소스 개수
- **Failed**: 실패한 리소스 개수
- **Success Rate**: 성공률 (%)

---

## 📝 로그 관리

- 위치: `logs/`
- 명명: 실행 스크립트명과 동일

```bash
# 로그 확인
tail -f logs/cb_create_preconditions.log
tail -f logs/cb_create_nova.log
tail -f logs/cb_2_delete.log
ls -lh logs/
```

**로그 파일 형식:**
```
➡️ 🔨 [1] Volume Type 생성
→ 결과코드: COMMON_OK
→ ID: vol-type-xxxxxx
```

---

## 🧩 사전 준비 사항

| 항목        | 설명                                        |
|-------------|---------------------------------------------|
| `jq`        | JSON 파싱 도구, 설치 필요                     |
| `bash`      | 4.x 이상 권장                                |
| `curl`      | API 요청용 CLI 도구                          |
| 실행 권한   | `main.sh` 및 하위 스크립트 실행 가능해야 함      |

**jq 설치 방법:**
```bash
# Ubuntu/Debian
sudo apt install -y jq

# CentOS/RHEL
sudo yum install -y jq

# 또는 main.sh와 동일한 경로에 jq 바이너리 파일 위치
```

---

## 🛠️ 문제 해결 가이드

| 문제                          | 해결 방법                                                    |
|-------------------------------|---------------------------------------------------------------|
| `'jq' is not installed` 에러 | `jq`가 설치되지 않았거나 경로에 없음 → 설치 또는 바이너리 위치 확인 |
| 로그 미생성                   | `logs/` 디렉터리 생성 여부 및 파일 쓰기 권한 확인             |
| 리소스 삭제 실패             | `ids.env` 파일 존재 여부 확인 → 1번 리소스 생성 후 삭제 시도   |
| API 401/403 오류             | `COOKIE_HEADER`, `PROJECT_ID` 값 만료 또는 오타 → 최신값으로 갱신   |
| 볼륨 관련 삭제 실패          | API 필드명 확인 (`volumeGroupIds`, `volumeGroupTypeIds`) |

**일반적인 문제:**
1. **인증 실패**: `COOKIE_HEADER` 값 확인 및 갱신
2. **네트워크 오류**: `DOMAIN` URL 확인
3. **리소스 충돌**: 네임스페이스/프로젝트 변경 또는 기존 리소스 정리
4. **권한 부족**: Provider ID 확인

**디버깅:**
```bash
# 상세 로그 확인
tail -f logs/cb_create_preconditions.log
tail -f logs/cb_create_nova.log
tail -f logs/cb_2_delete.log

# ids.env 파일 확인
cat contrabass_3.0.4/ids.env

# 환경 변수 확인
env | grep -E "(DOMAIN|COOKIE_HEADER|PROJECT_ID)"
```

---

## 📈 변경 이력

### v1.0.3 (2025-01-09)
- ✅ **Cinder 스크립트 대폭 확장 및 완성**
  - **QoS 관리 기능 추가**:
    - 볼륨 QoS 생성 및 메타데이터 설정 (read_iops_sec=100, write_iops_sec=100)
    - QoS 볼륨 타입 생성 및 연결
    - QoS 볼륨 생성 및 인스턴스 연결 테스트
  - **공유 볼륨 테스트 기능**:
    - Multi-attach 지원 볼륨 타입 생성
    - 공유 볼륨 생성 및 두 인스턴스에 동시 연결
    - 공유 볼륨 상태 관리 (AVAILABLE → in-use)
  - **볼륨 스냅샷 테스트 기능**:
    - 인스턴스 볼륨 스냅샷 생성
    - 스냅샷으로부터 새 인스턴스 생성
  - **인스턴스 명명 규칙 개선**:
    - `304bqa-shared1-{TS}`, `304bqa-shared2-{TS}` (공유 볼륨 테스트용)
    - `304bqa-snap-{TS}` (스냅샷 테스트용)
    - `304bqa-qos-{TS}` (QoS 테스트용)
  - **삭제 스크립트 최적화**:
    - QoS 관련 리소스 삭제 순서 추가
    - 의존성 고려한 11단계 삭제 프로세스
- ✅ **이미지 ID 사용 최적화**
  - Nova 스크립트: NONSTOP 인스턴스만 IMAGE_ID2 사용, 나머지는 IMAGE_ID 사용
  - Cinder 스크립트: 모든 인스턴스에서 IMAGE_ID 사용
- ✅ **API 응답 구조 개선**
  - QoS 생성 시 다양한 응답 구조 지원
  - 디버깅 정보 강화

### v1.0.2 (2025-01-09)
- ✅ **Nova 스크립트에 배치 그룹 기능 통합**
  - 호스트 개수 조회 기능 추가
  - Anti-affinity 정책을 가진 배치 그룹 생성
  - 호스트 개수+1 개의 인스턴스 생성 및 정책 검증
  - ERROR 상태 인스턴스 처리 로직 추가
- ✅ **Nova 삭제 스크립트에 배치 그룹 삭제 기능 통합**
  - 배치 그룹 인스턴스들 일괄 삭제 (ERROR 상태 포함)
  - 배치 그룹 삭제 기능 추가
  - JSON 배열 처리 및 특별한 삭제 로직 구현
- ✅ **Cinder 스크립트 기본 기능 완성**
  - Cinder용 DHCP 인스턴스 생성
  - 볼륨 스냅샷 생성 및 스냅샷으로부터 인스턴스 생성
  - ACTIVE 상태 대기 로직 추가
- ✅ **메뉴 구조 개선**
  - 별도 배치 그룹 메뉴 제거
  - Nova 스크립트에 통합된 배치 그룹 기능으로 단순화
- ✅ **파일 구조 정리**
  - 별도 배치 그룹 스크립트 파일들 제거
  - 더 깔끔한 모듈 구조

### v1.0.1 (2024-12-19)
- ✅ **모듈화된 리소스 생성 스크립트 추가**
  - 사전조건, Nova, Cinder, Neutron, Keystone, Swift, Octavia 모듈 분리
- ✅ **Nova 모듈 작성중**
  - DHCP/STATIC 인스턴스 생성 및 관리
  - 인스턴스 상세조회 및 목록 조회
  - 웹콘솔 생성 및 ACTIVE 상태 대기 (90초)
- ✅ **삭제 스크립트 최적화**
  - Nova 인스턴스 삭제 추가 (DHCP/STATIC)
  - 의존성 순서 고려한 삭제 순서 개선 (총 17단계)
  - API 필드명 수정 (`volumeGroupIds`, `volumeGroupTypeIds`)
  - 삭제 통계 카운터 수정
- ✅ **인증 시스템 개선**
  - `COOKIE` → `COOKIE_HEADER` 변수명 통일
  - Auth/Noauth 모드 지원
- ✅ **사전조건 스크립트 기능 강화**
  - Multi-attach volume type
  - Migration flavor
  - DHCP/STATIC 네트워크 및 서브넷
  - Volume Group Type/Group
- ✅ **Git 저장소 관리**
  - GitHub 브랜치 생성 및 코드 관리

### v1.0.0 (이전)
- 기본 리소스 생성/삭제 기능
- 단일 스크립트 구조

---

## ✅ 실행 요약

```bash
# 1. 권한 설정 및 실행
chmod +x main.sh
./main.sh

# 2. 메뉴 선택 후 Contrabass 3.0.4 테스트 수행
#    - Create Resources → 원하는 모듈 선택
#    - Delete Resources → 최적화된 삭제 수행

# 3. 결과 로그(logs/*.log)를 확인하여 설치 상태 및 서비스 구성 점검
```

이 스크립트는 사업QA파트의 콘트라베이스 3.0.4 버전의 자동화 테스트 스크립트입니다.
로그를 확인해 모든 테스트가 ✅ 통과했는지 확인하고, 서비스 상태를 다시 확인해 주세요.

---

## 🧾 작성자

- 사업수행1본부/사업품질팀/사업QA파트
- **최신 업데이트**: 2025-01-09 (v1.0.3)