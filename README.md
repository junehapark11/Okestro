# 🎯 Contrabass 3.0.4 Automation Script

> **제품 버전**: Contrabass 3.0.4  
> **스크립트 버전**: v1.0.0  
> **목적**: Contrabass 3.0.4 테스트 자동화

## 📚 목차

- [개요](#개요)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [주요 기능](#주요-기능)
- [리소스 생성 단계](#리소스-생성-단계)
- [로그 관리](#로그-관리)
- [사전 준비 사항](#사전-준비-사항)
- [문제 해결 가이드](#문제-해결-가이드)

---

## 🎯 개요

Contrabass 3.0.4 서비스 설치 후 QA 사전 점검을 위한 자동화 테스트 도구입니다.  
설치팀은 QA 투입 전 이 스크립트를 통해 설치 누락, 서비스 비정상 여부를 사전에 확인할 수 있습니다.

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
│   ├── cb_common.sh            # 공통 함수
│   ├── cb_main.sh              # 메뉴 인터페이스
│   ├── cb_1_create.sh          # 리소스 생성 (12단계)
│   ├── cb_2_delete.sh          # 리소스 삭제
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
DOMAIN="https://bqa.cmp.conole.okestro.cloud/v1/contrabass/admin"
COOKIE="_oauth2_proxy=..."
PROJECT_ID="549c3e5a9fad48b8bcca3755ebc17cfe"        # 테스트 프로젝트 ID
IMAGE_ID="0b1ba322-04b2-4217-901f-279b50f09947"      # 인스턴스 생성 시 사용할 이미지 ID
```

**환경 모드 설정 (Auth / Noauth):**
- 🔐 Auth: 인증 필요 (OAuth 쿠키)
- 🧪 Noauth: 로컬 테스트용 (인증 우회)

---

## 🖥️ 실행 방법

```bash
# 실행 권한 부여 및 시작
chmod +x main.sh
./main.sh
```

스크립트는 `main.sh`를 통해 실행되며, 메인 메뉴에서 Contrabass 3.0.4 TEST를 선택해 진입합니다.
이 과정에서 내부적으로 `contrabass_3.0.4/cb_main.sh`가 호출되어 메뉴 기반 테스트가 수행됩니다.

---

## 🛠️ 주요 기능

```bash
CONTRABASS 3.0.4 AUTOMATION MENU >
 1) CONTRABASS 3.0.4 TEST
 0) Exit TEST
```

**Contrabass 3.0.4 메뉴:**
```bash
1. Create Resources     # 리소스 생성 (12단계)
2. Delete Resources     # 가장 최근 리소스 세트 삭제
3. Delete All Resources # 모든 리소스 세트 삭제
4. Clear ids.env        # ID 기록 초기화
0. Exit                 # 종료
```

---

## 📦 리소스 생성 단계

### 🔧 Contrabass 3.0.4 테스트
- **🧭 목적**
OpenStack 환경에서 기본 리소스를 자동으로 생성 및 삭제하여 설치 상태를 점검합니다.

- **🛠️ 생성 리소스 (총 12개)**
1. VolumeType
2. Keypair
3. Flavor
4. Network
5. Subnet
6. SecGroup
7. Instance
8. Router
9. Volume
10. Backup

- **🗑️ 삭제 순서**
Instance → Subnet → Network → Flavor → Keypair → VolumeType → Router → SecGroup → Volume → Backup

---

## 📝 로그 관리

- 위치: `logs/`
- 명명: 실행 스크립트명과 동일

```bash
# 로그 확인
tail -f logs/cb_1_create.log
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
| API 401/403 오류             | `COOKIE`, `PROJECT_ID` 값 만료 또는 오타 → 최신값으로 갱신   |

**일반적인 문제:**
1. **인증 실패**: `COOKIE` 값 확인
2. **네트워크 오류**: `DOMAIN` URL 확인
3. **리소스 충돌**: 네임스페이스/프로젝트 변경 또는 기존 리소스 정리
4. **권한 부족**: Provider ID 확인

**디버깅:**
```bash
# 상세 로그 확인
tail -f logs/cb_1_create.log

# ids.env 파일 확인
cat contrabass_3.0.4/ids.env

# 환경 변수 확인
env | grep -E "(DOMAIN|COOKIE|PROJECT_ID)"
```

---

## ✅ 실행 요약

```bash
# 1. 권한 설정 및 실행
chmod +x main.sh
./main.sh

# 2. 메뉴 선택 후 Contrabass 3.0.4 테스트 수행

# 3. 결과 로그(logs/*.log)를 확인하여 설치 상태 및 서비스 구성 점검
```

이 스크립트는 QA 투입 전, 설치팀이 설치 누락이나 설정 오류 등을 사전에 점검할 수 있도록 합니다.
로그를 확인해 모든 테스트가 ✅ 통과했는지 확인하고, 서비스 상태를 다시 확인해 주세요.

---

## 🧾 작성자

- 사업수행1본부/사업품질팀/사업QA파트