## 🖥️ K8S API Automation Test

> **문서 범위:** 이 가이드는 `products/viola/` 폴더 내부 구조·스크립트·설정만 다룹니다.  
> 아래 경로는 모두 `products/viola/` 를 프로젝트 루트로 한 상대 경로입니다.

## 📚 목차

- [K8S API Automation Test](#k8s-api-automation-test)
- [사전 준비 사항](#사전-준비-사항)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [메뉴 흐름](#메뉴-흐름)
- [통합 파이프라인](#통합-파이프라인)
- [시나리오 개요](#시나리오-개요)
- [템플릿 사용 안내](#템플릿-사용-안내)
- [HTTP 호출·재시도·오류 처리](#http-호출재시도오류-처리)
- [시나리오 출력 포맷 (vl_log)](#시나리오-출력-포맷-vl_log)
- [로그](#로그)
- [jq 자동 설치](#jq-자동-설치)
- [Docker/Helm 이미지 Push](#dockerhelm-이미지-push)
- [Windows/WSL 사용 팁](#windowswsl-사용-팁)

---

## 🖥️ K8S API Automation Test

쿠버네티스(VIOLA) API를 cURL로 자동화하는 테스트 스위트입니다.<br>
대화형 메뉴로 Auth/Bearer 환경 선택, 시나리오별 리소스 생성/삭제, **통합 파이프라인**으로 Deploy↔Biz 반입·Harbor·post 검증, 로그 확인, 환경 변수 실시간 변경을 지원합니다.

---

## 🧩 사전 준비 사항

- **API Automation Test 를 위한 Docker/Helm 이미지** (`config/images/`에 배치)
- Bash 4.x 이상
- curl
- jq 1.6+
- nerdctl, helm (이미지/차트 Push 시, Biz 노드)
- Windows는 WSL(Ubuntu 등) 권장

---

## 📁 프로젝트 구조

```
product/viola
├── main.sh                          # 진입점(환경 선택, 메뉴, jq 자동 설치 등)
├── config/
│   ├── env.sh.template              # 환경 변수 템플릿(값 포함) → env.sh로 복사
│   ├── ids/                         # 생성된 리소스 식별자(예: ids.env)
│   ├── tools/jq.tar.gz              # 오프라인 jq 설치 번들
│   └── images/                      # Docker/Helm 테스트 이미지 보관 → 검증용 Docker/Helm 이미지를 여기에 배치필요!!
│        ├── docker                  # 시나리오 검증을 위해 필요한 Docker 이미지
│        │   ├── bitnami-mariadb_11.8.2-debian-12-r5.tar
│        │   ├── bitnami-mariadb_11.8.3-debian-12-r0.tar
│        │   ├── mariadb_lts-ubi9.tar
│        │   ├── nginx-custom_v1.0.tar
│        │   └── oguzpastirmaci-gpu-burn_latest.tar
│        └── helm                    # 시나리오 검증을 위해 필요한 Helm 이미지 
│            ├── mariadb-21.0.6.tgz
│            ├── mariadb-21.0.7.tgz
│            └── nginx-15.3.4.tgz
├── scripts/
│   ├── common/
│   │   ├── menu.sh                  # 메인 메뉴·시나리오 선택
│   │   ├── vl_env_flow.sh           # Auth/Bearer 환경 선택·종료 처리
│   │   ├── env_setup.sh             # 환경 설정 마법사 (메뉴 102)
│   │   ├── scenario_common.sh       # 시나리오 공통 (시작/종료, 실패 수집, delete 헬퍼)
│   │   ├── vl_http.sh               # HTTP 래퍼, API 성공/실패 출력, 오류 메시지 정제
│   │   ├── vl_token_refresh.sh      # Bearer 토큰 발급·자동 갱신 데몬
│   │   ├── timing.sh                # 시나리오·단계 타이머
│   │   ├── resource_ids.sh          # 리소스 ID 저장/조회 (ids.env)
│   │   ├── vl_get_resource_details.sh  # create GET 응답 리소스 상세 출력 (Deployment/Service/Pod 등)
│   │   ├── logging/                 # 시나리오 화면·로그 포맷 (vl_log, opt-in)
│   │   │   ├── vl_log.sh            # 진입점 (시나리오에서 source)
│   │   │   ├── vl_log_format.sh     # 단계 헤더, pass/fail 한 줄, 최종 실패 요약
│   │   │   ├── vl_log_api.sh        # POST/실패 KV 블록 (vl_http 훅)
│   │   │   └── vl_log_delete.sh     # delete 시나리오 공통 화면
│   │   └── pipeline/
│   │       ├── pipeline.sh          # 통합 파이프라인 오케스트레이션
│   │       ├── pipeline-env.sh      # Biz SSH, rsync, env 복사
│   │       └── biz-unpack.sh        # Biz 측 툴·이미지 압축 해제
│   ├── scenarios/
│   │   ├── create/                  # scenario_N_create.sh, scenario_abn_create.sh
│   │   └── delete/                  # scenario_N_delete.sh, all_scenarios_delete.sh
│   └── biz-cluster-script/          # Biz 클러스터 노드에서 실행 (root 권장)
│       ├── harbor-image-push/
│       │   ├── docker-image-push.sh
│       │   └── helm-push.sh
│       └── biz-validate/
│           ├── biz-common.sh
│           ├── s1_post.sh … s11_post.sh
│           └── s_abn_post.sh
└── templates/                       # 시나리오별 API 요청 JSON
    ├── s1/ … s11/
    └── s_abn/                       # 시나리오 90
```

---

## ⚙️ 환경 설정

0) 자동화 검증을 위한 Docker, Helm 이미지를 `config/images/` 에 배치

```bash
# 예: 별도 tar.gz 압축 해제 후 이동
tar -xzvf viola_test_image.tar.gz
mv ./viola_test_image/docker/* config/images/docker/
mv ./viola_test_image/helm/* config/images/helm/
```

1) 템플릿 복사 및 기본 환경 설정 — 최초 1회

```bash
cp config/env.sh.template config/env.sh
```

2) `main.sh` 실행 후 환경 변수 설정 (메뉴 102)

```bash
./main.sh
```

3) Biz 클러스터에서 Docker/Helm 이미지 Push

- **수동:** Biz 노드에서 아래 스크립트 실행
- **자동:** Deploy에서 `./main.sh` → **(92) 통합 파이프라인** → **1) Docker, Helm 이미지 ➜ Harbor push**

```bash
cd scripts/biz-cluster-script/harbor-image-push
./docker-image-push.sh
./helm-push.sh
```

4) 인증 환경 선택 및 환경 설정

- **[100] 환경 재선택** — Auth / Bearer
- **[102] 환경 설정 변경** (`scripts/common/env_setup.sh`)
  - Bearer: `2) USER_ID/USER_EMAIL/Password 변경`에서 Token 최초 발급 (저장 즉시 갱신 데몬 시작)
  - Auth: `1) Domain 변경` → `4) TOKEN 변경` 순으로 설정

모든 변경은 `config/env.sh`에 저장되며 이후 세션에서 재사용됩니다.

---

## ▶️ 실행 방법

**Deploy 서버**

```text
./main.sh
  → 시나리오(1~12, 90) API 생성/삭제
  → (91) 잔여 리소스 일괄 삭제
  → (선택) (92) 통합 파이프라인
```

**Biz 클러스터 노드** (post 검증, root 권장)

```bash
cd scripts/biz-cluster-script/biz-validate
./s1_post.sh <namespace>
./s_abn_post.sh <namespace>    # 시나리오 90
```

Biz post 로그 저장 위치는 `config/env.sh`의 `LOG_POST_DIR`을 따릅니다 (`env.sh.template` 참고).

시나리오 90 post는 통합 파이프라인 post 메뉴에 연결되어 있지 않습니다. Biz에서 `s_abn_post.sh`를 직접 실행하세요.

---

## 🧭 메뉴 흐름

```text
[ Flow ]
환경 선택 (Auth/Bearer)
  → 시나리오(1~12, 90) Create/Delete
  → (91) 잔여 리소스 전체 삭제
  → (선택) (92) 통합 파이프라인

[ Tools ]
100) 환경 재선택
101) 로그 확인
102) 환경 설정 변경
```

| 번호 | 요약 |
| --- | --- |
| 1~6, 9, 10, 11 | Create/Delete 스크립트 연동 |
| 7, 12 | VIOLA UI 수동 확인 |
| 8 | 준비 중 안내 위주 |
| 90 | 비정상 dataset TC (`scenario_abn_create.sh` / `scenario_abn_delete.sh`) |
| 91 | `all_scenarios_delete.sh` |
| 92 | 통합 파이프라인 |

---

## 🔗 통합 파이프라인 (92)

**위치:** `./main.sh` → **(92) 통합 파이프라인** (`scripts/common/pipeline/pipeline.sh`)

1. **사전 확인** — Biz 반입·SSH 조건 확인
2. **구간 선택**
   - **1) [pre]~[3]** — Deploy→Biz 반입, 이미지 해제·배치, Harbor push (API 미포함)
   - **2) post 검증** — Create 후 Biz `sN_post.sh` 원격 실행 (1, 2, 3, 4, 5, 6, 9, 11)
   - **3) 뒤로가기**
3. **Harbor** — Docker만 / Helm만 / 전부 / 건너뛰기
4. **로그** — `config/env.sh`의 `LOG_PIPELINE_DIR` 하위 (`env.sh.template` 기본값: `…/viola/pipeline`)

API(create/delete)는 메인 메뉴 시나리오에서만 실행합니다.

---

## 🧪 시나리오 개요

단계 이름 형식 예: `1-1. [AT-VLA-S03-001] Deployment 생성 1 (post)`

| 번호 | 시나리오 | 주요 리소스/행동 |
| --- | --- | --- |
| 1 | 기본 리소스 생성/배포 | ConfigMap, Secret, SA, Role·Binding, ResourceQuota, PV·PVC, Deployment, Service |
| 2 | 배치/스케줄 | Job, CronJob, DaemonSet, StatefulSet |
| 3 | 네트워크 검증 | Service, Ingress, TLS Secret, NetworkPolicy |
| 4 | HPA 오토스케일링 | HPA, Deployment |
| 5 | VPA 오토스케일링 | VPA, Deployment |
| 6 | 서비스 메시(Istio) | Istio, DestinationRule, VirtualService, Gateway |
| 7 | 대시보드 확인 | UI Dashboard |
| 8 | 추가 클러스터 | 준비 중 안내 |
| 9 | MariaDB Helm | Service-Catalog, Deploy, StorageClass/PV·PVC |
| 10 | GPU 부하 테스트 | GPU Pod |
| 11 | CSI MariaDB | StatefulSet, Service, StorageClass |
| 12 | Grafana 연동 | UI 수동 확인 |
| 90 | 비정상 dataset TC | `templates/s_abn/` |

### vl_log 적용 현황

| 구분 | vl_log |
| --- | --- |
| Create S01~S06, S09~S11, abn | ✅ `source scripts/common/logging/vl_log.sh` |
| Create S03 | ✅ 참조 구현 (명시적 `vl_log_step_*` + phase 요약) |
| Create S01·S09·S11·abn | ✅ adapter wrapper (`start_step_timer` / `record_step_result` 훅) |
| Delete S01~S06, S09~S11, abn | ✅ `vl_log_delete_*` (S03 delete 루프 패턴) |
| `all_scenarios_delete.sh` | ✅ source 적용, 벌크 오케스트레이터는 요약형 echo 유지 |

반복되는 GET 상세 출력은 `vl_get_resource_details.sh`에 공통 함수로 추가합니다.

---

## 📦 템플릿 사용 안내

- `templates/sN/`에 시나리오별 API 요청 JSON이 있습니다.
- `envsubst`로 `config/env.sh`·`ids.env` 값이 치환됩니다.
- 필요한 필드만 환경에 맞게 최소 수정 후 사용하세요.

---

## 🔁 HTTP 호출·재시도·오류 처리

공통 모듈: `scripts/common/vl_http.sh`

- Bearer/Auth 헤더, `call_api_post_with_parsing` / `call_api_get_with_parsing` / `call_api_delete_with_parsing`
- 재시도·타임아웃: `config/env.sh`의 `MAX_RETRIES`, `RETRY_DELAY`, `TIMEOUT_SECONDS`
- 성공/실패 출력: `print_api_success`, `handle_api_failure` (vl_log 사용 시 `vl_log_api.sh`가 훅으로 대체)
- **오류 메시지 공통 정제** (`vl_http.sh`)
  - `format_error_message_display` — K8s/nodePort 등 패턴 요약
  - `viola_normalize_failure_message` — JSON `.message` 추출 후 위 포맷 적용 (`record_failure`·vl_log 공통)
  - `viola_parse_api_failure` — HTTP 코드 + 본문 파싱 (503/502/504 매핑 포함)

Bearer 만료 보호 (`vl_token_refresh.sh`):

- API 호출 직전 JWT `exp` 검사, 120초 이하이면 `reissue_token`
- 데몬 없을 때도 `ensure_valid_bearer_token`으로 401 방지

---

## 📋 시나리오 출력 포맷 (vl_log)

`scripts/common/logging/` — 시나리오 스크립트에서 **opt-in** (`source "$PROJECT_ROOT/scripts/common/logging/vl_log.sh"`).

파일 tee·타이머는 기존 `scenario_common` + `init_logging`이 담당하고, vl_log는 **콘솔·로그 파일에 찍히는 단계별 표시**만 담당합니다.

### 모듈 역할

| 파일 | 역할 |
| --- | --- |
| `vl_log.sh` | 진입점, 하위 모듈 로드, `vl_http` API 출력 훅 |
| `vl_log_format.sh` | `vl_log_phase_header`, `vl_log_step_open/pass/fail`, `vl_log_print_scenario_failed_details` |
| `vl_log_api.sh` | `📮 POST 결과` / `📄 실패 결과` KV 블록 |
| `vl_log_delete.sh` | `vl_log_delete_get_ok`, `vl_log_delete_delete_ok` 등 delete 공통 |
| `vl_get_resource_details.sh` | create GET 상세 — `print_deployment/service/pod_*`, `print_storageclass_details_from_body` (`vl_log.sh`가 함께 로드) |

### 출력 규칙

- **소단계 시작:** `📋 N-M. [AT-VLA-…] 제목 (POST|GET|DELETE)` — `start_step_timer` 호출 시 `vl_log.sh`가 구분선+📋 자동 출력 (`vl_log_step_open` 직후 호출은 중복 방지)
- **소단계 성공/실패:** step_name 그대로 — `✅ 1-1. [AT-VLA-S03-001] Deployment 생성 1 (post)` / `❌ 1-1. …`
- **대단계 요약** (`vl_log_phase_pass` / `vl_log_phase_fail`): `vl_log_phase_header` 제목 기준  
  - 성공: `✅ pass | INT-VLA-031 | nginx deployment 생성`  
  - 실패: `❌ fail | INT-VLA-031 | nginx deployment 생성`
- **시나리오 최종 실패 목록:** `integration_id | automation_id | tcname | HTTP … - 원인` (AT 단위)

### 실패 처리 패턴

```bash
# POST 실패 — handle_api_failure 가 이미 출력한 경우
record_failure "$step_name" "$LAST_FAILURE_HTTP_CODE" "$LAST_FAILURE_MESSAGE"
record_step_result "$step_name" "false" ...
vl_log_step_fail "$step_name"    # VL_LOG_API_FAIL_SUMMARY_DONE 으로 중복 방지

# GET/수동 실패
viola_record_step_failure "$step_name" "$http_code" "$body"   # record_failure + vl_log_step_fail 한 번에
record_step_result "$step_name" "false" ...
```

- `record_failure` — `failed_steps[]` 수집만 (출력 없음), `viola_normalize_failure_message`로 저장 시 정제
- `viola_record_step_failure` — `scenario_common.sh`, vl_log 활성 시 화면 출력까지 한 번에

---

## 🧾 로그

`products/viola/` 안에는 로그 디렉터리가 없습니다. 저장 위치는 `config/env.sh` (또는 `main.sh` bootstrap)의 변수로 지정합니다.

| 구분 | 설정 변수 (`env.sh.template`) | 파일명 예 |
| --- | --- | --- |
| 시나리오 Create | `LOG_CREATE_DIR` | `scenario_3_create_20260609_172824.log` |
| 시나리오 Delete | `LOG_DELETE_DIR` | `scenario_3_delete_20260609_130948.log` |
| Biz post | `LOG_POST_DIR` | `s1_post_*.log` 등 |
| 통합 파이프라인 | `LOG_PIPELINE_DIR` | `pipeline_*.log`, `pipeline_post_*.log` |

- 시나리오 로그 초기화: `start_scenario_common` → `init_logging`
- 감사 로그(옵션): `ENABLE_EXECUTION_AUDIT_LOG=true` 시 `log_execution` 누적

---

## 🛠️ jq 자동 설치

`main.sh` 실행 시:

1. jq가 있으면 버전/경로만 출력 후 진행
2. 없으면 apt 시도 → 실패 시 `config/tools/jq.tar.gz`로 설치

---

## 🚚 Docker/Helm 이미지 Push

Biz 노드에서 **직접** 실행할 때 (`scripts/biz-cluster-script/harbor-image-push/`).

**사전 조건**

- `config/images/docker`, `config/images/helm` 이미지 준비
- Biz에서 `./main.sh` → 102로 Harbor/repo 환경 설정 완료

### Docker

```bash
bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh
bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh config/images/docker
bash scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh -h
```

- `nerdctl login` → `load` → Harbor `library/` 로 tag/push
- 환경변수: `HARBOR_USERNAME`, `HARBOR_PASSWORD`

### Helm

```bash
bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh
bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh charts <harbor-host>
bash scripts/biz-cluster-script/harbor-image-push/helm-push.sh -h
```

- `helm registry login` → OCI push (`--insecure-skip-tls-verify`)

통합 파이프라인 **(92) → 1)** 에서는 Deploy가 SSH로 위 스크립트를 호출하며, Docker만/Helm만/전부/건너뛰기를 선택할 수 있습니다.

---

## 🪟 Windows/WSL 사용 팁

- WSL(Ubuntu 등) 권장
- Windows 경로는 `/mnt/c/...` 형태로 접근
- apt 제한 시 `config/tools/jq.tar.gz` 번들 사용

---

### 라이선스

내부 테스트 도구로 제공됩니다. 외부 배포 전 라이선스/보안 검토가 필요할 수 있습니다.
