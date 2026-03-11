# 🎯 Contrabass 3.0.4 Automation Project Summary

## 📋 프로젝트 개요

**프로젝트명**: API 자동화 테스트 통합 스크립트  
**목적**: Contrabass 3.0.4, BF 3.0.4.23, Ceph SDS+ 서비스의 API 자동화 테스트  
**최종 업데이트**: 2026년 2월 4일

### 지원 모듈

1. **Contrabass 3.0.4** – OpenStack 서비스 자동화 테스트 (Nova, Cinder, Keystone, Swift, Octavia, Barbican 등)
2. **BF 3.0.4.23** – BootFactory 기능 테스트
3. **Ceph SDS+** – Ceph 스토리지 서비스 테스트 (Cluster, RBD, RGW, CephFS, Management)

### 최근 변경 사항 (2026-02)

- 스크립트 이름 통일: `cb_1_create.sh` → `cb_create_menu.sh`, `cb_3_delete_all.sh` → `cb_delete_all.sh`
- 미사용 스크립트 제거: `cb_2_delete.sh` 삭제
- BF 모듈 버전: `BF_3.0.4.33` → `modules/bf_3.0.4.23` (디렉터리·문서 반영)
- 공통 환경 설정: `config/env/env.sh`, `config/env/env.sh.template` 기준으로 통합

---

## 📁 디렉터리 구조

```
contrabass-3.0.4-automation/
├── main.sh                          # 메인 실행 스크립트
├── config/                          # 설정 (환경 변수·설정 플로우·인증서)
│   ├── env/                         # 환경 변수 설정
│   │   ├── env_setup.sh             # 환경 설정 플로우 (input_env_values, show_current_env)
│   │   ├── env.sh                   # 공통 환경 변수 (실사용)
│   │   └── env.sh.template          # 환경 변수 템플릿
│   ├── ids/                         # 리소스 ID (제품별)
│   │   ├── ids.contrabass.env       # Contrabass 생성 리소스 ID
│   │   └── ids.ceph.env             # Ceph SDS+ 생성 리소스 ID
│   └── certs/                       # SSL 인증서 (Barbican 등, server.pfx)
├── lib/                             # 제품 전용 lib (UI는 상위 common-rf/lib/ui.sh 사용)
│   └── env_check.sh                 # 환경 확인 (curl, jq)
├── modules/contrabass/                # Contrabass 3.0.4 모듈
│   ├── cb_main.sh                   # 메인 메뉴
│   ├── cb_common.sh                  # 공통 함수
│   ├── cb_create_menu.sh            # 리소스 생성 메뉴 허브
│   ├── cb_create_preconditions.sh   # 사전조건 생성
│   ├── cb_create_nova.sh            # Nova 리소스 생성
│   ├── cb_create_cinder.sh           # Cinder 리소스 생성
│   ├── cb_create_keystone.sh         # Keystone 리소스 생성
│   ├── cb_create_swift.sh            # Swift 리소스 생성
│   ├── cb_create_octavia.sh          # Octavia 리소스 생성
│   ├── cb_create_barbican.sh         # Barbican SSL 인증서·로드밸런서 생성
│   ├── cb_delete_all.sh             # 전체 삭제
│   ├── cb_delete_preconditions.sh   # 사전조건만 삭제
│   ├── cb_delete_nova.sh            # Nova만 삭제
│   ├── cb_delete_cinder.sh           # Cinder만 삭제
│   ├── cb_delete_octavia.sh          # Octavia만 삭제
│   ├── cb_delete_barbican.sh         # Barbican만 삭제
│   ├── cb_delete_keystone.sh         # Keystone만 삭제
│   ├── cb_delete_swift.sh            # Swift만 삭제
│   ├── cb_token_refresh.sh           # 토큰 발급·갱신
│   ├── cb_select_provider.sh         # 공급자 선택
│   ├── cb_select_project.sh          # 프로젝트 선택
│   ├── cb_select_image.sh            # 이미지 선택
│   └── README.md                    # Contrabass 모듈 문서
├── modules/bf_3.0.4.23/                     # BF 3.0.4.23 모듈
│   └── bf_main.sh                   # BF 메인 스크립트
├── modules/sds_plus/                   # Ceph SDS+ 모듈
│   ├── ceph_main.sh                 # Ceph 메인 메뉴
│   ├── ceph_cluster.sh              # Cluster/Pool 관리
│   ├── ceph_block.sh                # RBD 블록 스토리지
│   ├── ceph_object.sh               # RGW 오브젝트 스토리지
│   ├── ceph_file.sh                 # CephFS 파일 스토리지
│   ├── ceph_management.sh            # 서비스/데몬 관리
│   ├── ceph_token_refresh.sh        # 토큰 관리
│   └── ceph_common.sh               # 공통 함수
├── logs/                            # 로그 디렉토리
├── jq                               # jq 바이너리 (Linux 등)
├── README.md                        # 상세 사용 가이드
├── PROJECT_SUMMARY.md               # 본 문서
└── CEPH_PROJECT_SUMMARY.md          # Ceph 모듈 요약
```

---

## 🚀 메뉴 구조

### 메인 메뉴

```text
API AUTOMATION MENU >
 1) CONTRABASS 3.0.4 (자동 토큰 관리)
 2) BF 3.0.4 (기능 테스트)
 3) Ceph SDS+ (스토리지 테스트)
 0) Exit TEST
```

### Contrabass 3.0.4 메뉴

```text
 1) Create Resources   # 리소스 생성 (서브메뉴: 사전조건, Nova, Cinder 등)
 2) Delete Resources   # 리소스 삭제 (서브메뉴: Delete All / 항목별 삭제)
 3) Clear ids.contrabass.env  # ID 기록 초기화
 4) Back
 0) Exit Test
```

### Create Resources 서브메뉴

```text
 1) 사전조건 (Prerequisites)   # Volume Type, Keypair, Flavor, Network 등
 2) Nova                       # 인스턴스, 배치 그룹, 스냅샷 등
 3) Cinder                     # QoS, 공유 볼륨, 볼륨 스냅샷 등
 4) Keystone                   # 프로젝트 쿼터 제한 등
 5) Swift                      # 볼륨 백업·복원
 6) Octavia                    # 로드밸런서
 7) Barbican                   # SSL 인증서 업로드, SSL 로드밸런서
 8) Back
 0) Exit Test
```

### Delete Resources 서브메뉴

```text
 1) Delete All Resources    # ids.contrabass.env 기준 의존성 순서 일괄 삭제
 2) Delete Preconditions Only
 3) Delete Nova Only
 4) Delete Cinder Only
 5) Delete Octavia Only
 6) Delete Barbican Only
 7) Delete Keystone Only
 8) Delete Swift Only
 9) Back
 0) Exit Test
```

---

## ⚙️ 환경 설정

- **공통 환경**: `config/env/env.sh` (실사용), `config/env/env.sh.template` (복사 후 수정)
- **설정 경로**: `cp config/env/env.sh.template config/env/env.sh` 후 `config/env/env.sh` 편집
- **Contrabass**: 메뉴에서 「환경변수 설정 → 새로운 설정 적용」으로 공급자/프로젝트/이미지 선택 시 `config/env/env.sh`에 자동 반영

---

## 🔧 기술 스택

- **언어**: Bash
- **의존성**: curl, jq
- **인증**: JWT 토큰 자동 발급·갱신 (8분 주기)
- **로그**: `logs/` 디렉터리 with 타임스탬프
- **리소스 추적**: `config/ids/ids.contrabass.env`, `config/ids/ids.ceph.env`

---

## 📝 사용 방법

```bash
# 1. 디렉터리 이동
cd /path/to/contrabass-3.0.4-automation

# 2. 환경 설정 (최초 1회)
cp config/env/env.sh.template config/env/env.sh
vim config/env/env.sh   # USER_ID, PASSWORD_BASE64, DOMAIN, PROJECT_ID 등 설정

# 3. 실행
chmod +x main.sh
./main.sh
```

---

**작성·최신화**: 2026년 2월 4일
