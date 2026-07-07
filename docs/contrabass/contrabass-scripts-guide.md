# 🎯 Contrabass 3.0.4 Automation Script

> **제품 버전**: Contrabass 3.0.4  
> **스크립트 버전**: v3.1  
> **목적**: Contrabass 3.0.4 테스트 자동화 (모듈화 버전)

## 📚 목차

- [개요](#개요)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [주요 기능](#주요-기능)
- [모듈별 리소스 생성](#모듈별-리소스-생성)
- [리소스 삭제](#리소스-삭제)
- [로그 관리](#로그-관리)
- [사전 준비 사항](#사전-준비-사항)
- [문제 해결 가이드](#문제-해결-가이드)

---

## 🎯 개요

Contrabass 3.0.4 서비스 설치 후 QA api 자동화 테스트 도구입니다.  
**모듈화된 구조**로 각 OpenStack 서비스별 리소스 생성을 독립적으로 관리할 수 있습니다.  
설치팀은 QA 투입 전 이 스크립트를 통해 설치 누락, 서비스 비정상 여부를 사전에 확인할 수 있습니다.

---

## 📁 프로젝트 구조

실제 스크립트 위치: `products/contrabass/scripts/contrabass/`

```
contrabass-3.0.4-automation/
├── main.sh                              # 전체 실행 진입점
├── common/                              # 공통 기능 모듈
│   (env_check: lib/env_check.sh)     # 환경 확인 (jq 등)
│   (UI: 상위 common-rf/lib/ui.sh)      # UI 및 출력
├── scripts/contrabass/                    # Contrabass 3.0.4 스크립트
# 리소스 ID는 config/ids/ids.contrabass.env 에서 관리
│   ├── cb_common.sh                     # 공통 함수 (인증 처리)
│   ├── cb_token_refresh.sh              # 토큰 관리 스크립트
│   ├── cb_main.sh                        # 메뉴 인터페이스
│   ├── cb_create_menu.sh                    # 리소스 생성 메뉴 허브
│   ├── cb_2_delete.sh                    # 리소스 삭제 (최신 세트)
│   ├── cb_delete_all.sh                # 전체 리소스 삭제
│   ├── cb_create_preconditions.sh        # 사전조건 리소스 생성
│   ├── cb_create_nova.sh                 # Nova 리소스 생성
│   ├── cb_create_cinder.sh               # Cinder 리소스 생성
│   ├── cb_create_keystone.sh             # Keystone 리소스 생성
│   ├── cb_create_swift.sh                # Swift 리소스 생성
│   ├── cb_create_octavia.sh             # Octavia 리소스 생성
│   ├── cb_create_barbican.sh            # Barbican SSL 인증서 및 로드밸런서 생성
│   ├── cb_delete_preconditions.sh        # 사전조건 리소스 삭제
│   ├── cb_delete_nova.sh                 # Nova 리소스 삭제
│   ├── cb_delete_cinder.sh               # Cinder 리소스 삭제
│   ├── cb_delete_keystone.sh             # Keystone 리소스 삭제
│   ├── cb_delete_swift.sh                # Swift 리소스 삭제
│   ├── cb_delete_octavia.sh              # Octavia 리소스 삭제
│   ├── cb_delete_barbican.sh             # Barbican 리소스 삭제
│   └── README.md                         # 이 파일
└── logs/                                 # 로그 디렉토리
    ├── token.log
    ├── token_daemon_*.pid
    ├── contrabass/
    │   ├── cb_create_preconditions_*.log
    │   ├── cb_create_nova_*.log
    │   ├── cb_create_cinder_*.log
    │   └── ...
    └── ...
```

---

## ⚙️ 환경 설정

테스트 환경에서는 프로젝트 공통 `config/env.sh` 파일 내 필수 변수들을 반드시 설정해야 합니다.

### 환경 설정 방법
```bash
# 환경 파일 작성 (프로젝트 루트에서)
cp config/env.sh.template config/env.sh   # 템플릿이 있으면 복사
vim config/env.sh                             # 해당 파일에서 환경별 확인된 변수 값 설정
```

### 필수 환경 변수
```bash
DOMAIN="https://304test.console.cmp.okestro.cloud/v1/contrabass/admin"
PROJECT_ID="549c3e5a9fad48b8bcca3755ebc17cfe"
PROVIDER_ID="your-provider-id"
IMAGE_ID="0b1ba322-04b2-4217-901f-279b50f09947"
```

### 공급자 / 프로젝트 / 이미지 3개 선택 후 ENV 반영

메인 메뉴에서 **1) 환경변수 설정 (새로 입력)**을 선택한 뒤, **「새로운 설정을 적용하시겠습니까?」에서 [1] 새로운 설정 적용**을 선택하면,  
스크립트가 **1/3 공급자 → 2/3 프로젝트 → 3/3 이미지** 순으로 목록을 조회·선택하고, 선택한 값을 **`config/env.sh`**에 자동으로 저장합니다.

| 구분 | 저장되는 변수 | 설명 |
|------|----------------|------|
| 1/3 공급자 | `PROVIDER_ID`, `PROVIDER_NAME` | 공급자 목록 API에서 선택한 값 |
| 2/3 프로젝트 | `PROJECT_ID` | 선택한 공급자 하위 프로젝트 목록에서 선택한 값 |
| 3/3 이미지 | `IMAGE_ID` | 이미지 목록에서 선택한 값 |

**사용 API**

| 구분 | API | 비고 |
|------|-----|------|
| 공급자 목록 | `GET $DOMAIN/infra/provider` | 선택 시 PROVIDER_ID, PROVIDER_NAME 저장 |
| 프로젝트 목록 | `GET $DOMAIN/provider/projects?page=0&size=2000` | 선택한 공급자의 `data[0].providers[].children[]` 사용. X-Project-Id 사전 불필요 (`/role` 경로는 Cookie 인증에서 401) |
| 이미지 목록 | 이미지 조회 API | 선택 시 IMAGE_ID 저장 |

**기존 설정 사용** 또는 **새로 입력 후 [2] 기존 설정 유지**를 선택하면, 위 선택 단계 없이 `config/env.sh`에 이미 있는 값을 그대로 사용합니다.

### 인증 모드 설정
스크립트는 두 가지 인증 모드를 지원합니다:

1. **AUTH_COOKIE 모드** (권장)
   ```bash
   export AUTH_COOKIE="_oauth2_proxy=..."
   ```
   - OAuth 쿠키 기반 인증

2. **ACCESS_TOKEN 모드**
   ```bash
   export ACCESS_TOKEN="..."
   export REFRESH_TOKEN="..."
   ```
   - Bearer 토큰 기반 인증
   - 자동 토큰 갱신 지원

---

## 🖥️ 실행 방법

```bash
# 실행 권한 부여 및 시작
chmod +x main.sh
./main.sh
```

스크립트는 `main.sh`를 통해 실행되며, 메인 메뉴에서 **Contrabass 3.0.4 TEST**를 선택해 진입합니다.

---

## 🛠️ 주요 기능

### 메인 메뉴
```bash
CONTRABASS 3.0.4 AUTOMATION MENU >
 1) CONTRABASS 3.0.4 TEST
 0) Exit TEST
```

### Contrabass 3.0.4 서브메뉴
```bash
1. Create Resources     # 모듈화된 리소스 생성
2. Delete Resources     # 최적화된 리소스 삭제
3. Delete All Resources # 모든 리소스 세트 삭제
4. Clear ids.contrabass.env  # ID 기록 초기화 (config/ids/ids.contrabass.env)
0. Exit                 # 종료
```

### Create Resources 메뉴
```bash
1) 사전조건 (Prerequisites)  # Volume Type, Keypair, Flavor, Network 등
2) Nova                      # 인스턴스 생성, 배치 그룹, 스냅샷 등
3) Cinder                    # QoS, 공유 볼륨, 스냅샷 테스트
4) Keystone                  # 프로젝트 쿼터 제한 테스트
5) Swift                     # 볼륨 백업 및 복원 테스트
6) Octavia                   # 로드밸런서 생성 및 관리
7) Barbican                  # SSL 인증서 업로드 및 SSL 로드밸런서 생성
0) Back
```

---

## 📦 모듈별 리소스 생성

### 1. 사전조건 (Prerequisites) ✅

**생성 리소스:**
- **Volume Type**: Multi-attach 지원 볼륨 타입
- **Keypair**: SSH 키페어 생성
- **Flavor**: 기본 인스턴스 타입
- **Migration Flavor**: 마이그레이션용 인스턴스 타입
- **DHCP Network/Subnet**: 자동 IP 할당 네트워크
- **STATIC Network/Subnet**: 수동 IP 할당 네트워크
- **Security Group**: 기본 보안 그룹 (TCP 80 허용)
- **Router**: 네트워크 라우터
- **Static Port**: 고정 IP 포트
- **Volume Group Type**: 볼륨 그룹 타입
- **Volume Group**: 볼륨 그룹

---

### 2. Nova ✅

**생성 리소스:**
- **Instance 1 (DHCP)**: DHCP 네트워크를 사용한 인스턴스 생성
- **Instance 2 (STATIC)**: STATIC 네트워크와 포트를 사용한 인스턴스 생성
- **Instance 상세조회**: 각 인스턴스의 상태 및 정보 확인
- **Instance 목록 조회**: 최근 10개 인스턴스 목록 확인
- **웹콘솔 생성**: VNC 프로토콜을 사용한 원격 접근
- **Instance 사양 변경**: 마이그레이션 플레이버로 리사이즈 (RESIZE 후 inst ACTIVE 확인: poll + Status/Name/ID)
- **네트워크 추가**: 인스턴스에 추가 네트워크 연결
- **Instance 스냅샷**: 인스턴스 스냅샷 생성 및 스냅샷으로부터 인스턴스 생성
- **Instance 3 (NONSTOP)**: 무중단 인스턴스 생성 및 무중단 리사이즈 테스트
- **볼륨 스냅샷 조회**: 인스턴스 스냅샷 생성 후 자동 생성된 볼륨 스냅샷 조회
- **배치 그룹 기능**:
  - 호스트 개수 조회: 컴퓨트 호스트 개수 확인
  - 배치 그룹 생성: Anti-affinity 정책을 가진 서버 그룹 생성
  - 배치 인스턴스 생성: 호스트 개수+1 개의 인스턴스를 배치 그룹에 생성
  - Anti-affinity 정책 검증: 마지막 인스턴스가 ERROR 상태가 되는지 확인
- **인스턴스 제어 테스트**: Soft Reboot, Hard Reboot, Shutdown 기능 테스트
- **inst ACTIVE 확인**: 초반 3대 일괄 settled poll 후 inst별 Status/Name/ID 확인
- **상태 대기**: 스냅샷 이미지 AVAILABLE 등 (inst ACTIVE 확인과 별도)

---

### 3. Cinder ✅

**생성 리소스:**
- **QoS 관리**:
  - 볼륨 QoS 생성: QoS specs 생성 (read_iops_sec=100, write_iops_sec=100)
  - QoS 메타데이터 추가: QoS에 성능 제한 설정 추가
  - QoS 볼륨 타입 생성: QoS가 적용된 볼륨 타입 생성
  - 볼륨 타입과 QoS 연결: 볼륨 타입에 QoS 정책 연결
  - QoS 볼륨 생성: QoS specs이 적용된 볼륨 생성
  - QoS 테스트 호스트: QoS 볼륨을 연결할 인스턴스 생성
  - QoS 볼륨 연결: QoS 볼륨을 인스턴스에 연결하여 성능 제한 테스트
- **공유 볼륨 테스트**:
  - 공유 가능 볼륨 타입: Multi-attach 지원 볼륨 타입 생성
  - 공유 볼륨 생성: 인스턴스 연결용 공유 볼륨 생성
  - 공유 호스트 1/2: 공유 볼륨을 연결할 두 개의 인스턴스 생성
  - 볼륨 연결: 동일 볼륨을 두 인스턴스에 동시 연결 테스트
- **볼륨 스냅샷 테스트**:
  - 스냅샷 소스 인스턴스: 볼륨 스냅샷 생성을 위한 인스턴스
  - 볼륨 스냅샷 생성: 인스턴스 볼륨의 스냅샷 생성
  - 스냅샷 인스턴스: 볼륨 스냅샷으로부터 새 인스턴스 생성
  - 스냅샷 기반·업로드 이미지 inst ACTIVE 확인: POST 후 poll + Status/Name/ID 확인 (단독 inst)
- **상태 대기**: 볼륨·스냅샷·이미지 AVAILABLE/ACTIVE 대기

---

### 4. Keystone ✅

**생성 리소스:**
- **보안 그룹 생성**: 쿼터 테스트용 보안 그룹 생성
- **프로젝트 생성**: 쿼터 제한 테스트용 프로젝트 생성
- **프로젝트 쿼터 조회**: 현재 프로젝트의 쿼터 정보 확인
- **프로젝트 쿼터 수정**: 인스턴스 수를 1로 제한
- **첫 번째 인스턴스 생성**: 쿼터 내에서 인스턴스 생성 (성공해야 함)
- **두 번째 인스턴스 생성**: 쿼터 초과 시도 (실패해야 함)
- **생성된 인스턴스 확인**: 쿼터 제한이 올바르게 작동하는지 검증

---

### 5. Swift ✅

**생성 리소스:**
- **Swift 백업용 인스턴스 생성**: 백업 테스트용 인스턴스 생성
- **Swift 백업용 인스턴스 ACTIVE 확인**: poll 후 Status/Name/ID 확인
- **백업 스케줄 전 볼륨 ID resolve**: 부트 볼륨 ID 내부 조회 (try_step 없음)
- **볼륨 증분백업 스케줄링 생성**: 증분 백업 스케줄 등록
- **볼륨 백업 생성**: 수동 백업 생성
- **볼륨 백업 AVAILABLE 상태 대기**: 백업이 완료될 때까지 대기 (최대 10분)
- **볼륨 백업 복원**: 백업으로부터 볼륨 복원
- **복원된 볼륨 AVAILABLE 상태 대기**: 복원된 볼륨이 준비될 때까지 대기 (최대 10분)
- **복원된 볼륨으로 인스턴스 생성**: 복원된 볼륨을 사용한 인스턴스 생성
- **복원된 인스턴스 ACTIVE 확인**: poll 후 Status/Name/ID 확인

---

### 6. Octavia ✅

**생성 리소스:**
- **Octavia 인스턴스 3대 일괄 생성 (DHCP)**: LB 백엔드 1·2 + 임계치/스케일용 인스턴스 3
- **Octavia 인스턴스 3대 ACTIVE 확인**: 일괄 settled poll 후 inst별 Status/Name/ID 확인 (Cinder 패턴)
- **LB 생성 전 IP/AZ/HV resolve**: 3대 IP + inst3 AZ/Hypervisor 내부 조회 (env fallback, try_step 없음)
- **분산처리 로드밸런서 (staged)**: LB shell → ACTIVE → listener → ACTIVE → pool/members/HM → ACTIVE
- **임계치/스케일 로드밸런서 (staged)**: 동일 staged 흐름 + scalePolicy·createPoolMemberInstance

---

### 7. Barbican ✅

**생성 리소스:**
- **로컬 인증서 파일 확인**: `config/certs/server.pfx` 파일 존재 및 크기 확인
- **SSL 인증서 업로드 (Barbican)**: 
  - 로컬 `config/certs/server.pfx` 파일을 Barbican에 업로드
  - Secret 생성 및 Secret ID/Ref 저장
  - 만료일 설정 (현재 시간 + 1년)
- **Barbican 인스턴스 2대 일괄 생성 (DHCP)**: SSL LB 백엔드용 인스턴스 1·2
- **Barbican 인스턴스 2대 ACTIVE 확인**: 일괄 settled poll 후 inst별 Status/Name/ID 확인 (Cinder 패턴)
- **LB 생성 전 IP resolve**: 2대 IP 내부 조회 (try_step 없음)
- **SSL 로드밸런서 생성 (TERMINATED_HTTPS)**: 
  - monolithic POST 후 **ACTIVE poll 대기** (Octavia 임계치 LB와 동일 로그 형식)
  - 리스너 생성 (TERMINATED_HTTPS, 포트 443)
  - SSL 인증서 연결 (`defaultTlsContainerRef` 사용)
  - 풀 생성 (ROUND_ROBIN 알고리즘, HTTP 프로토콜)
  - 풀 멤버 생성 (두 인스턴스 연결, 포트 80)
  - 헬스 모니터 생성 (HTTP 타입)

**사전 준비 사항:**
- `config/certs/server.pfx` 파일이 `config/certs/` 디렉토리에 있어야 합니다.
- 폐쇄망 환경에서는 인증서 파일을 미리 배치해야 합니다.

---

## 🗑️ 리소스 삭제

### 최적화된 삭제 순서
의존성을 고려한 삭제 순서로 리소스 충돌을 방지합니다.

#### Nova 리소스 삭제 순서
```bash
1. Instance 1 삭제 (DHCP)
2. Instance 2 삭제 (STATIC)
3. Instance 3 삭제 (NONSTOP)
4. 스냅샷 인스턴스 삭제
5. 배치 그룹 인스턴스들 삭제 (ERROR 상태 포함)
6. 인스턴스 스냅샷 삭제
7. 인스턴스 스냅샷으로 자동 생성된 볼륨 스냅샷 삭제
8. 배치 그룹 삭제
```

#### Cinder 리소스 삭제 순서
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

#### 사전조건 리소스 삭제 순서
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

#### Keystone 리소스 삭제 순서
```bash
1. 쿼터 테스트 인스턴스 삭제
2. 쿼터 테스트 보안 그룹 삭제
3. 쿼터 테스트 프로젝트 삭제
```

#### Swift 리소스 삭제 순서
```bash
1. 복원된 인스턴스 삭제
2. 복원된 볼륨 삭제
3. 볼륨 백업 삭제
4. Swift 백업용 인스턴스 삭제
```

#### Octavia 리소스 삭제 순서
```bash
# 삭제 전: 대상 LB 2개 ACTIVE preflight 확인
1. Octavia 인스턴스 1 삭제 (LB 백엔드 1)
2. Octavia 인스턴스 2 삭제 (LB 백엔드 2)
3. 임계치용 로드밸런서 삭제 (LB 2)
4. 분산처리 로드밸런서 삭제
5. Octavia 인스턴스 3 삭제 (임계치/스케일용)
```

#### Barbican 리소스 삭제 순서
```bash
1. Barbican 인스턴스 1 삭제
2. Barbican 인스턴스 2 삭제
3. SSL 로드밸런서 삭제
4. SSL 인증서 Secret 삭제
```

### 삭제 통계
- **Total**: 시도한 리소스 총 개수
- **Success**: 성공한 리소스 개수
- **Failed**: 실패한 리소스 개수
- **Success Rate**: 성공률 (%)

---

## 📝 로그 관리

### 로그 파일 위치
- 위치: `logs/contrabass/` 디렉토리
- 명명 규칙: `cb_{create|delete}_{module}_{timestamp}.log`
  - 예: `cb_create_nova_251104_1106.log`
  - 예: `cb_delete_cinder_251104_1203.log`

### 로그 형식
```bash
========================== New Log Created [251104_1106] ===========================
➡️ 🔨 [1] Volume Type 생성
──────────────────────────────────────────────────────────
🔄 [TOKEN] Checking token validity...
✅ 토큰 상태 확인 완료
→ 결과코드: COMMON_OK
→ ID: vol-type-xxxxxx
──────────────────────────────────────────────────────────
```

### 로그 확인 방법
```bash
# 실시간 로그 확인
tail -f logs/contrabass/cb_create_nova_*.log

# 최근 로그 파일 확인
ls -lth logs/contrabass/ | head -10

# 특정 로그 파일 내용 확인
cat logs/contrabass/cb_create_preconditions_*.log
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

# macOS
brew install jq
```

### 🪟 폐쇄망 Windows 환경에서 실행하기

Windows 환경에서 이 프로젝트를 실행하려면 WSL(Windows Subsystem for Linux)이 필요합니다.  
폐쇄망 환경에서도 WSL을 설치할 수 있도록 필요한 파일을 미리 준비해야 합니다.

#### 📦 사전 준비 

1. **Git Bash 포터블 버전**
2. **WSL2 커널 업데이트 패키지**
3. **Debian rootfs (bash, curl 포함)**

#### 🔧 폐쇄망 Windows PC에서 설치

##### 1단계: WSL 기능 활성화

**방법 A: PowerShell (관리자 권한)**
```powershell
dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
Restart-Computer
```

**방법 B: GUI**
1. 제어판 → 프로그램 및 기능 → Windows 기능 켜기/끄기
2. 다음 항목 체크:
   - `Linux용 Windows 하위 시스템` (Windows Subsystem for Linux)
   - `가상 머신 플랫폼` (Virtual Machine Platform)
3. 확인 → 재부팅

##### 2단계: WSL2 커널 업데이트 설치

재부팅 후, 관리자 권한 PowerShell에서:
```powershell
msiexec /i wsl_update_x64.msi
wsl --set-default-version 2
```

##### 3단계: Debian 설치

Git Bash를 관리자 권한으로 실행 후:
```bash
# 설치 경로 생성
mkdir -p /c/WSL/Debian

# Debian 가져오기
wsl --import Debian /c/WSL/Debian /c/Users/사용자명/Desktop/wsl/debian-rootfs-final.tar.gz
```

##### 4단계: WSL 실행 및 프로젝트 실행

```bash
# Git Bash에서
wsl -d Debian

# WSL Debian에서
cd /mnt/c/Users/사용자명/Desktop/contrabass-3.0.4-automation
chmod +x main.sh scripts/contrabass/*.sh jq curl-linux-x86_64
./main.sh
```
---

## 🛠️ 문제 해결 가이드

| 문제                          | 해결 방법                                                    |
|-------------------------------|---------------------------------------------------------------|
| `'jq' is not installed` 에러 | `jq`가 설치되지 않았거나 경로에 없음 → 설치 또는 바이너리 위치 확인 |
| 로그 미생성                   | `logs/contrabass/` 디렉터리 생성 여부 및 파일 쓰기 권한 확인             |
| 리소스 삭제 실패             | `config/ids/ids.contrabass.env` 파일 존재 여부 확인 → 1번 리소스 생성 후 삭제 시도   |
| API 401/403 오류             | `AUTH_COOKIE` 또는 `ACCESS_TOKEN` 값 만료 또는 오타 → 최신값으로 갱신   |
| 로드밸런서 삭제 실패          | 로드밸런서가 `ACTIVE` 상태인지 확인 → `PENDING_*` 상태에서는 삭제 불가 |

**일반적인 문제:**
1. **인증 실패**: `AUTH_COOKIE` 또는 `ACCESS_TOKEN` 값 확인 및 갱신
2. **네트워크 오류**: `DOMAIN` URL 확인

---

## ✅ 실행 요약

```bash
# 1. 권한 설정 및 실행
chmod +x main.sh
./main.sh

# 2. 메뉴 선택 후 Contrabass 3.0.4 테스트 수행
#    - Create Resources → 원하는 모듈 선택
#    - Delete Resources → 최적화된 삭제 수행

# 3. 결과 로그(logs/contrabass/*.log)를 확인하여 설치 상태 및 서비스 구성 점검
```

이 스크립트는 사업QA파트의 콘트라베이스 3.0.4 버전의 자동화 테스트 스크립트입니다.  
로그를 확인해 모든 테스트가 ✅ 통과했는지 확인하고, 서비스 상태를 다시 확인해 주세요.

---

## 🧾 작성자

- 사업수행1본부/사업품질팀/사업QA파트
- **최신 업데이트**: 2026-01-14 (v3.1)
