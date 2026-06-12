# Contrabass 3.0.4 Automation Script

> **통합 API 자동화 테스트 도구**  
> Contrabass 3.0.4, BF 3.0.4, CEPH (SDS+) 서비스 자동화 테스트를 지원합니다.

## 📋 목차

- [개요](#개요)
- [주요 기능](#주요-기능)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [모듈별 기능](#모듈별-기능)
- [사전 준비 사항](#사전-준비-사항)
- [문제 해결](#문제-해결)

---

## 🎯 개요

이 프로젝트는 **Contrabass 3.0.4**, **BF 3.0.4**, **CEPH (SDS+)** 서비스의 API 자동화 테스트를 위한 통합 스크립트입니다.

### 지원 모듈

1. **Contrabass 3.0.4** - OpenStack 서비스 자동화 테스트
2. **BF 3.0.4** - BootFactory 기능 테스트
3. **CEPH (SDS+)** - Ceph 스토리지 서비스 테스트

### 주요 특징

- ✅ **자동 토큰 관리**: JWT 토큰 자동 발급 및 갱신
- ✅ **모듈화 구조**: 각 서비스별 독립적인 스크립트 관리
- ✅ **상세 로깅**: 모든 API 호출 및 결과 로그 기록
- ✅ **리소스 추적**: 생성된 리소스 ID 자동 저장 및 관리
- ✅ **공통 환경 설정**: `config/env.sh`로 통합 환경 변수 관리

---

## 🚀 주요 기능

### 메인 메뉴

```bash
API AUTOMATION MENU >
 1) CONTRABASS 3.0.4 (자동 토큰 관리)
 2) BF 3.0.4 (기능 테스트)
 3) CEPH (SDS+) (스토리지 테스트)
 0) Exit TEST
```

### 공통 기능

- **JSON 파서 선택**: jq 기반 JSON 파싱
- **자동 토큰 관리**: 토큰 발급 및 주기적 갱신 (8분 주기)
- **로그 관리**: 타임스탬프 기반 로그 파일 생성
- **리소스 ID 관리**: `config/ids/` 하위 제품별 파일(ids.contrabass.env, ids.ceph.env)에 생성된 리소스 ID 저장

---

## 📁 프로젝트 구조

```
contrabass-3.0.4-automation/
├── main.sh                          # 메인 실행 스크립트
├── config/                          # 설정
│   ├── env/                         # 환경 변수 설정
│   │   ├── env_setup.sh             # 환경 설정 플로우
│   │   ├── env.sh                   # 공통 환경 변수 (실사용)
│   │   └── env.sh.template          # 환경 변수 템플릿
│   ├── ids/                         # 리소스 ID (제품별)
│   │   ├── ids.contrabass.env       # Contrabass 생성 리소스 ID
│   │   └── ids.ceph.env             # CEPH (SDS+) 생성 리소스 ID
│   └── certs/                       # SSL 인증서 (server.pfx 등)
├── lib/                             # 제품 전용 lib (UI는 상위 common-rf/lib/ui.sh 사용)
│   └── env_check.sh                 # 환경 확인 (curl, jq)
├── scripts/contrabass/                # Contrabass 3.0.4 스크립트
│   ├── cb_main.sh                   # 메인 메뉴
│   ├── cb_create_menu.sh            # 리소스 생성 메뉴
│   ├── cb_delete_all.sh             # 전체 삭제(작업중, 사용금지)
│   ├── cb_create_*.sh                # 각 서비스별 생성 스크립트
│   │   ├── cb_create_barbican.sh     # Barbican SSL 인증서 및 로드밸런서 생성
│   │   └── ...
│   ├── cb_delete_*.sh                # 각 서비스별 삭제 스크립트
│   │   ├── cb_delete_barbican.sh     # Barbican 리소스 삭제
│   │   └── ...
│   ├── cb_token_refresh.sh           # 토큰 관리
│   └── cb_common.sh                  # 공통 함수
├── scripts/bf_3.0.4.23/                     # BF 3.0.4 스크립트
│   ├── bf_main.sh                    # BF 메인 스크립트
│   └── ...                           # BF 관련 스크립트
├── scripts/sds_plus/                    # CEPH (SDS+) 스크립트
│   ├── ceph_main.sh                  # Ceph 메인 메뉴
│   ├── ceph_cluster.sh               # Cluster/Pool 관리
│   ├── ceph_block.sh                 # RBD 블록 스토리지
│   ├── ceph_object.sh                # RGW 오브젝트 스토리지
│   ├── ceph_file.sh                  # CephFS 파일 스토리지
│   ├── ceph_management.sh            # 서비스/데몬 관리
│   ├── ceph_token_refresh.sh         # 토큰 관리
│   └── ceph_common.sh                # 공통 함수
├── logs/                             # 로그 디렉토리
├── jq                                # jq 바이너리 (Linux용)
└── curl-linux-x86_64                 # curl 바이너리 (Linux용)
```

---

## ⚙️ 환경 설정

### 1. 환경 변수 설정

```bash
# 템플릿 파일 복사
cp config/env.sh.template config/env.sh

# 환경 변수 편집
vim config/env.sh
```

### 2. 필수 환경 변수

#### 공통 설정
```bash
# 인증 정보
export USER_ID="your-user-id"
export PASSWORD_BASE64="base64-encoded-password"
export ACCESS_TOKEN=""  # 자동 발급됨
export REFRESH_TOKEN="" # 자동 발급됨

# Contrabass 설정
export DOMAIN="https://tst.console.bf.okestro.cloud/v1/contrabass/admin"
export PROJECT_ID="your-project-id"   # 아래 "공급자/프로젝트/이미지 선택"으로도 설정 가능
export PROVIDER_ID="your-provider-id"
export IMAGE_ID="your-image-id"

# BF 설정
export BF_DOMAIN="https://tst.console.bf.okestro.cloud/v1/bootfactory"
export BF_PROVIDER_ID="your-bf-provider-id"
export BF_USER_USER_ID="your-bf-user-id"

# CEPH (SDS+) 설정
export CEPH_DOMAIN="https://tst.console.bf.okestro.cloud/v1/storage/ceph/api"
export CEPH_PROVIDER_ID="your-ceph-provider-id"
export CEPH_CLUSTER_ID="your-ceph-cluster-id"
export CEPH_RGW_DAEMON_NAME="your-rgw-daemon-name"
export CEPH_HOSTS='["host1", "host2", "host3"]'
```

#### Contrabass: 공급자 / 프로젝트 / 이미지 선택 후 env.sh 자동 반영

**1) 환경변수 설정 (새로 입력)** → **「새로운 설정을 적용하시겠습니까?」에서 [1] 새로운 설정 적용**을 선택하면,  
스크립트가 **1/3 공급자 → 2/3 프로젝트 → 3/3 이미지** 순으로 목록을 조회·선택하고, 선택한 값을 **`config/env.sh`**에 자동으로 저장합니다.

- **PROVIDER_ID**: 공급자 목록 API에서 선택한 값이 `env.sh`에 반영됨  
- **PROJECT_ID**: 선택한 공급자 하위 프로젝트 목록에서 선택한 값이 반영됨  
- **IMAGE_ID**: 이미지 목록에서 선택한 값이 반영됨  

**사용 API**

| 구분 | API | 비고 |
|------|-----|------|
| 공급자 목록 | `GET $DOMAIN/infra/provider` | 선택 시 PROVIDER_ID, PROVIDER_NAME 저장 |
| 프로젝트 목록 | `GET $DOMAIN/provider/projects?page=0&size=2000` | 선택한 공급자의 `data[0].providers[].children[]` 사용. X-Project-Id 사전 불필요 (`/role` 경로는 Cookie 인증에서 401) |
| 이미지 목록 | 이미지 조회 API | 선택 시 IMAGE_ID 저장 |

**2) 기존 설정 사용** 또는 **새로 입력 후 [2] 기존 설정 유지**를 선택하면, 위 선택 단계 없이 `env.sh`에 이미 있는 값을 그대로 사용하고 Create/Delete 메뉴로 진행합니다.

### 3. 의존성 확인

스크립트 실행 전 다음 도구가 필요합니다:

- **curl**: HTTP 요청 (시스템 설치 또는 프로젝트 바이너리)
- **jq**: JSON 파싱 (시스템 설치 또는 프로젝트 바이너리)

**설치 방법:**
```bash
# macOS
brew install curl jq

# Ubuntu/Debian
sudo apt install -y curl jq

# CentOS/RHEL
sudo yum install -y curl jq
```

---

## 🖥️ 실행 방법

### 기본 실행

```bash
# 실행 권한 부여
chmod +x main.sh

# 스크립트 실행
./main.sh
```

### 실행 흐름

1. **JSON 파서 선택**: jq 선택
2. **메인 메뉴**: 테스트할 모듈 선택
3. **서브 메뉴**: 각 모듈별 기능 선택
4. **자동 토큰 관리**: 토큰 자동 발급 및 갱신
5. **로그 기록**: 모든 작업이 `logs/` 디렉토리에 기록됨

---

## 📦 모듈별 기능

### 1. Contrabass 3.0.4

OpenStack 서비스 자동화 테스트 모듈입니다.

#### 주요 기능

- **리소스 생성**
  - 사전조건: Volume Type, Keypair, Flavor, Network 등
  - Nova: 인스턴스 생성, 배치 그룹, 스냅샷
  - Cinder: QoS 관리, 공유 볼륨, 볼륨 스냅샷
  - Neutron: 라우터 인터페이스
  - Keystone: 프로젝트 쿼터 제한
  - Swift: 볼륨 백업 및 복원
  - Octavia: 로드밸런서 생성
  - Barbican: SSL 인증서 업로드 및 SSL 로드밸런서 생성 (TERMINATED_HTTPS)

- **리소스 삭제**
  - 전체 삭제: ids.contrabass.env 기준 의존성 순서로 일괄 삭제(구현중))
  - 항목별 삭제: 사전조건 / Nova / Cinder / Octavia / Barbican / Keystone / Swift 중 선택 삭제

#### 메뉴 구조

```bash
CONTRABASS 3.0.4 TEST MENU >
 1) Create Resources     # 리소스 생성
 2) Delete Resources     # 리소스 삭제
 3) Clear ids.contrabass.env  # ID 기록 초기화
 4) Back
 0) Exit
```

---

### 2. BF 3.0.4

BootFactory 기능 테스트 모듈입니다.

#### 주요 기능

**Create Resources 실행 시 포함되는 테스트 (총 22단계):**

1. **인증 및 기본 정보**
   - 관리자 로그인 확인
   - 마이페이지 조회
   - 시작 화면 설정 저장 및 반영 확인

2. **솔루션 및 연결 관리**
   - CONTRABASS 연결 관리 확인
   - 설치된 솔루션 정보 조회

3. **계정 관리**
   - 계정 목록 조회
   - 계정 상세 조회

4. **역할(Role) 관리**
   - 역할 목록 조회
   - 역할 상세 조회
   - 역할명 중복 확인
   - 역할 생성 (admin, user)
   - 역할 수정
   - 역할 부여 및 회수
   - 해당 역할을 가진 계정 목록 조회

5. **로그 및 알림**
   - 감사로그 조회 (info 키워드, 10개)
   - 최근 접속 로그 조회 (최근 10개)
   - 최근 알림 조회 (최근 10개)
   - 실시간 알림 끄기

#### 메뉴 구조

```bash
▶ MAIN MENU > BF 3.0.4.23 TEST
 1) Create Resources (기능 테스트 실행)
 2) Back
 0) Exit Test
```

**Create Resources 선택 시** 22단계의 자동화 테스트가 실행됩니다.

---

### 3. CEPH (SDS+)

Ceph 스토리지 서비스 테스트 모듈입니다.

#### 주요 기능

- **Cluster 관리**
  - Pool 생성 (Replicated, Erasure Coded)
  - EC Profile 생성 및 관리

- **Block Storage (RBD)**
  - RBD Image 생성
  - RBD Image Snapshot 생성

- **Object Storage (RGW)**
  - RGW User 생성
  - RGW User Role 생성
  - **RGW Bucket 생성** ✨ (최신 추가)
  - **RGW Bucket Lifecycle 설정** ✨ (최신 추가)
  - Bucket 삭제 (User 삭제 전 실행)

- **File Storage (CephFS)**
  - CephFS 파일시스템 생성
  - CephFS 볼륨그룹 생성
  - CephFS 서브볼륨 생성
  - CephFS 스냅샷 생성

- **Management**
  - NFS 서비스 생성/삭제
  - MDS 서비스 생성/삭제
  - RGW 서비스 생성/삭제

#### 메뉴 구조

```bash
CEPH (SDS+) TEST MENU >
 1) Create    - 리소스 생성
 2) Delete    - 리소스 삭제
 3) Show IDs  - 저장된 리소스 ID 보기
 4) Clear IDs - 저장된 리소스 ID 초기화
 b) Back to MAIN MENU
 0) Exit
```

---

## 📝 사전 준비 사항

### 필수 요구사항

1. **시스템 요구사항**
   - Bash 4.0 이상
   - curl (HTTP 클라이언트)
   - jq (JSON 파서)

2. **네트워크 접근**
   - API 서버에 대한 네트워크 접근 권한
   - HTTPS 연결 가능

3. **인증 정보**
   - 사용자 ID 및 비밀번호 (Base64 인코딩)
   - 또는 유효한 ACCESS_TOKEN, REFRESH_TOKEN

4. **환경 변수 설정**
   - `config/env.sh` 파일에 모든 필수 환경 변수 설정

---

## 🔧 문제 해결

### 일반적인 문제

#### 1. 토큰 발급 실패

**증상**: `❌ 토큰 발급 실패`

**해결 방법**:
- `config/env.sh`에서 `USER_ID`, `PASSWORD_BASE64` 확인
- 네트워크 연결 확인
- API 서버 상태 확인

#### 2. jq 명령어를 찾을 수 없음

**증상**: `jq: command not found`

**해결 방법**:
```bash
# 시스템에 jq 설치
brew install jq  # macOS
sudo apt install jq  # Ubuntu/Debian

# 또는 프로젝트의 jq 바이너리 사용 (Linux)
export PATH="$PATH:$(pwd)"
```

#### 3. 리소스 삭제 실패

**증상**: 특정 리소스 삭제가 실패함

**해결 방법**:
- `config/ids/ids.contrabass.env` 파일에서 리소스 ID 확인
- 수동으로 리소스 삭제 후 해당 ids 파일 업데이트
- 또는 "Delete All Resources" 옵션 사용

#### 4. 환경 변수 로드 실패

**증상**: `⚠️ env.sh 파일이 존재하지 않습니다.`

**해결 방법**:
```bash
# 템플릿에서 복사
cp config/env.sh.template config/env.sh

# 환경 변수 설정
vim config/env.sh
```

### 로그 확인

모든 작업 로그는 `logs/` 디렉토리에 저장됩니다:

```bash
# 최근 로그 확인
ls -lt logs/ | head -10

# 특정 로그 파일 확인
cat logs/ceph_object_create_20250130_143000.log
```

---

**마지막 업데이트**: 2026-02-04
