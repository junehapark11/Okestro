# VIOLA K8s API Automation Test

> **문서 범위:** `automation-unified` 레포의 `products/viola/` 제품 자동화를 다룹니다.  
> 아래 경로는 `products/viola/` 를 기준으로 한 상대 경로입니다.

VIOLA 쿠버네티스 API를 cURL로 검증하는 Bash 기반 테스트 스위트입니다.  
Deploy 서버에서 API 생성·삭제를 실행하고, Biz 클러스터에서 post 검증 및 Harbor 이미지 push를 수행합니다.

---

## 목차

- [사전 준비](#사전-준비)
- [실행 가이드](#실행-가이드)
- [프로젝트 구조](#프로젝트-구조)
- [메뉴 안내](#메뉴-안내)
- [시나리오 개요](#시나리오-개요)
- [일괄 실행 (b)](#일괄-실행-b)
- [로그](#로그)
- [코드 수정 시 참고](#코드-수정-시-참고)
- [관련 문서](#관련-문서)

---

## 사전 준비

| 구분 | 내용 |
| --- | --- |
| 실행 환경 | Linux 또는 WSL(Ubuntu 등). Windows 네이티브 셸은 비권장 |
| 필수 도구 | Bash 4+, curl, jq 1.6+ (`main.sh` 실행 시 jq 미설치면 자동 설치 시도) |
| Biz 전용 | nerdctl, helm |
| <strong style="color:#c0392b;">⚠️ 검증파일</strong> | <strong style="color:#c0392b;">Deploy 서버의 특정 경로에 테스트 이미지, 테스트 tool 반입 완료된 상태</strong> |
| VIOLA 환경 | 대상 NAMESPACE 사전 생성, API 접근 가능한 Deploy/Biz 서버 |

---

## 실행 가이드

레포 루트(`automation-unified/`)에서 아래 순서로 진행합니다.

```bash
./run.sh
# → [2] VIOLA
# → 인증 방식 선택 (Auth / Bearer)
# → 환경 설정 (Domain, Namespace 등 → config/env.sh 저장)
# → [p] 통합 파이프라인
# → 1) Docker, Helm 이미지 ➜ SSH 및 테스트 tool/이미지 경로 정보 입력 ➜ Harbor push
```

```text
① Deploy 서버에 테스트 tool·검증 이미지(tar/zip) 반입
② ./run.sh → VIOLA → 인증 방식 선택 → 환경 설정 (Domain, Namespace 등)
③ [p] 통합 파이프라인 → 1) Docker, Helm 이미지 ➜ SSH·tool/이미지 경로 입력 ➜ Harbor push
④ 시나리오 Create → [p] 통합 파이프라인 ➜ 2) API Post 검증 → 시나리오 Delete
   (또는 [b] 일괄 실행으로 ④를 선택 범위만큼 create→post→delete 연속 수행)
```

### ① Deploy 서버 — 테스트 tool·이미지 반입

Harbor push 대상이 될 테스트 검증 이미지(Docker tar·Helm chart), 자동화 tool 파일(tar/zip)를 Deploy 서버의 특정 경로에 반입하여 준비합니다.

### ② 인증·환경 설정

```bash
./run.sh
# → [2] VIOLA
# → 인증 방식 선택 (Auth / Bearer)
# → 환경 설정 (Domain, Namespace 등 → config/env.sh 저장)
```

| 인증 방식 | 환경 |
| --- | --- |
| **Auth** | CMP 환경 |
| **Bearer** | BootFactory 환경 |

최초 실행 시 `config/env.sh.template` 이 `config/env.sh` 로 자동 생성됩니다.  
이후 변경은 메인 메뉴 **[100] 환경 재선택**, **[101] 환경 설정 변경** 을 사용합니다.

**Biz SSH·tool/이미지 경로**는 ③ 파이프라인 실행 시 입력·`config/env.sh` 저장됩니다.

### ③ [p] 통합 파이프라인 → 1) Docker, Helm 이미지 ➜ Harbor push

메인 메뉴 **[p] 통합 파이프라인** → **1) Docker, Helm 이미지 ➜  Harbor push**

| 단계 | 내용 |
| --- | --- |
| pre-condition 확인 | Deploy 서버에 검증 tool·이미지 반입 확인 |
| 입력 | Biz SSH (IP, user, port) · 자동화 tool/검증 이미지 경로 입력 → `config/env.sh` 저장 |
| [1] | 자동화 tool/검증 이미지 압축 파일을 Deploy 서버 → Biz 서버로 이동 |
| [2] | Biz 서버에서 이동한 파일 압축 해제·배치 && harbor repository에 이미지 push |

### ④ 시나리오 실행

- 메인 메뉴에서 시나리오 번호 선택 → [1] Create / [2] Delete.
- 파이프라인 **[2) API Post 검증]** 은 각 시나리오의 리소스 Create 완료 후, Deploy 서버에서 Biz 서버의 `sN_post.sh` 를 원격 실행합니다.
- cf ) 시나리오 **abn** post는 파이프라인에 없으므로 Biz에서 `s_abn_post.sh` 를 직접 실행하세요.

- **[b] 시나리오 별 전체 일괄 실행** 을 통해 각 고객사의 요구사항에 맞는 시나리오가 선택이 되며 선택된 시나리오가 create → post → delete 단계를 수행합니다.

- 잔여 리소스 정리는 **[103] 잔여 리소스 전체 삭제**.

---

## 프로젝트 구조

```
products/viola/
├── main.sh                          # 진입점 — 환경 로드, Auth/Bearer 선택, 메뉴 루프
├── config/
│   ├── env.sh.template              # 환경 변수 템플릿 → env.sh 로 복사·편집
│   └── images/                      # 테스트용 Docker/Helm 아티팩트 (Biz 배치 후 사용)
│       ├── docker/                  # .tar 이미지
│       └── helm/                    # .tgz 차트
├── scripts/
│   ├── common/
│   │   ├── menu.sh                  # 메인 메뉴·시나리오 선택·실행
│   │   ├── vl_env_flow.sh           # Auth/Bearer 환경 선택·종료 처리
│   │   ├── env_setup.sh             # 환경 설정 마법사 (메뉴 101)
│   │   ├── scenario_common.sh       # 시나리오 공통 (시작/종료, 실패 수집, delete 헬퍼)
│   │   ├── vl_http.sh               # API HTTP 호출 래퍼
│   │   ├── vl_token_refresh.sh      # Bearer 토큰 발급·자동 갱신
│   │   ├── timing.sh                # 단계별 타이머
│   │   ├── resource_ids.sh          # 리소스 ID 저장/조회
│   │   ├── vl_get_resource_details.sh  # K8S 리소스별 GET 응답 상세 출력
│   │   ├── logging/                 # 시나리오 화면·로그 포맷
│   │   ├── batch/                   # 일괄 실행(b) — create→post→delete
│   │   └── pipeline/                # 통합 파이프라인(p) — Deploy↔Biz 반입·Harbor·post
│   ├── scenarios/
│   │   ├── create/                  # scenario_N_create.sh
│   │   └── delete/                  # scenario_N_delete.sh, all_scenarios_delete.sh
│   └── biz-cluster-script/          # Biz 노드 스크립트 (root 권장)
│       ├── harbor-image-push/       # Docker·Helm → Harbor push
│       └── biz-validate/            # sN_post.sh — 시나리오별 post 검증
└── templates/                       # 시나리오별 API 요청 JSON (s1/ … s11/, s_abn/)
```

공용 라이브러리: 레포 루트 `lib/` (`ui.sh`, `env_check.sh`, `logger.sh`, `token.sh` 등)

---

## 메뉴 안내

실행 순서는 [실행 가이드](#실행-가이드)를 참고하세요.

| 메뉴 | 설명 |
| --- | --- |
| **1~6, 9~11** | 시나리오 Create / Delete |
| **7, 8, 12** | UI 수동 확인 (스크립트 미제공) |
| **abn** | 비정상 dataset TC |
| **b** | 일괄 실행 — 선택 범위 내 create → post → delete |
| **p** | 통합 파이프라인 — 1) Harbor push · 2) API Post 검증 |
| **100** | 환경 재선택 (Auth / Bearer) |
| **101** | 환경 설정 변경 |
| **102** | 로그 조회 |
| **103** | 잔여 리소스 전체 삭제 |
| **0** | 제품 선택 메뉴로 나가기 (`run.sh` 사용 시) |

---

## 시나리오 개요

| 번호 | 시나리오 | 주요 검증 대상 |
| --- | --- | --- |
| 1 | 기본 리소스 생성·배포 | ConfigMap, Secret, RBAC, Quota, PV/PVC, Deployment, Service, 스케줄 백업 |
| 2 | 배치·스케줄 | Job, CronJob, DaemonSet, StatefulSet |
| 3 | 네트워크 | Service, Ingress, TLS Secret, NetworkPolicy |
| 4 | HPA | HPA, Deployment |
| 5 | VPA | VPA, Deployment |
| 6 | 서비스 메시 (Istio) | DestinationRule, VirtualService, Gateway |
| 7 | 대시보드 | VIOLA UI 수동 확인 |
| 8 | 추가 클러스터 | 준비 중 (3.0.4+) |
| 9 | MariaDB Helm | Service Catalog, Helm 배포/업그레이드/롤백 |
| 10 | GPU 부하 | GPU Pod |
| 11 | CSI MariaDB | StatefulSet, StorageClass, 업그레이드/롤백 |
| 12 | Grafana | VIOLA UI 수동 확인 (3.0.5+) |
| abn | 비정상 dataset | 의도적 실패 케이스 (`templates/s_abn/`) |

---

## 일괄 실행 (b)

메뉴 **[b] 시나리오 별 전체 일괄 실행** — 선택 범위 내 **create → post → delete** 연속 실행.

- 범위 : 요구사항(Helm, GPU, StorageClass 등)에 따라 시나리오를 조합하여 일괄 수행
- S01~S06: 기본으로 수행되는 시나리오
- S09~S11: 각 요구사항에 맞게 조합됨

---

## 로그

레포 루트 **`logs/viola/`** 아래 저장 (`products/viola/` 내부 아님).

| 구분 | 기본 경로 |
| --- | --- |
| Create | `logs/viola/create/` |
| Delete | `logs/viola/delete/` |
| Biz post | `logs/viola/scen-post-logs/` |
| 파이프라인 | `logs/viola/pipeline/` |

경로 변경: `config/env.sh`의 `LOG_*_DIR` · 확인: 메뉴 **[102] 로그 조회**

---

## 코드 수정 시 참고

| 작업 | 수정 위치 |
| --- | --- |
| 새 API 단계 추가 | `scripts/scenarios/create|delete/scenario_N_*.sh`, `templates/sN/*.json` |
| 메뉴에 시나리오 연결 | `scripts/common/menu.sh` |
| 환경 변수 추가 | `config/env.sh.template`, `scripts/common/env_setup.sh` |
| post 검증 추가 | `scripts/biz-cluster-script/biz-validate/sN_post.sh`, `pipeline.sh` |
| Harbor push 대상 변경 | `config/images/`, `harbor-image-push/*.sh` |

구현 상세(HTTP 호출, 재시도, 로그 포맷 등)는 `scripts/common/` 소스를 참고하세요.

---

### 라이선스

내부 테스트 도구로 제공됩니다. 외부 배포 전 라이선스·보안 검토가 필요할 수 있습니다.
