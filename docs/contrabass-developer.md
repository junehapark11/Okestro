# CONTRABASS 개발자 문서

이 문서는 개발 저장소에서 CONTRABASS 자동화를 수정하거나 사용자 배포본을 만드는 담당자를 위한 문서입니다. 사용자 실행 절차는 [contrabass-guide.md](contrabass-guide.md)를 참고합니다.

이 파일은 사용자 배포본에 포함되지 않습니다.

---

## 개발 저장소와 사용자 배포본

개발 저장소에서는 `./run.sh`로 기존 구조를 그대로 실행합니다.

```text
automation-unified/
├── run.sh
├── lib/
├── products/contrabass/
│   ├── main.sh
│   ├── config/
│   └── scripts/
├── report/
│   ├── runs/
│   └── output/
├── logs/
└── tools/
```

사용자 배포본은 다음 명령으로 생성합니다.

```bash
./tools/package/build_distribution.sh
```

결과:

```text
dist/automation-unified-user/
├── run.sh
├── config/contrabass/
├── docs/
├── logs/
├── report/
│   ├── runs/
│   └── output/
└── .runtime/
```

`.runtime/`에는 실행 코드, 공통 라이브러리, 리포트 엔진, `jq`, `curl`, 결과서 바이너리가 들어갑니다. 사용자 설정과 산출물은 배포본 루트의 `config/`, `logs/`, `report/`를 사용합니다.

---

## 경로 계약

`lib/layout.sh`가 코드 위치와 사용자 데이터 위치를 구분합니다.

| 변수 | 개발 저장소 | 사용자 배포본 |
| --- | --- | --- |
| `AU_RUNTIME_ROOT` | 저장소 루트 | `<배포본>/.runtime` |
| `AU_DATA_ROOT` | 저장소 루트 | 배포본 루트 |
| `AU_CONFIG_ROOT` | 사용하지 않고 제품 `config/` | `<배포본>/config` |
| `CB_CONFIG_DIR` | `products/contrabass/config` | `<배포본>/config/contrabass` |
| `AU_LOG_ROOT` | `logs/` | `<배포본>/logs` |
| `AU_RESULTS_ROOT` | `report/` | `<배포본>/report` |

새 사용자 데이터 경로는 제품 내부 `config/`를 직접 가정하지 말고 `CB_CONFIG_DIR`, `ENV_FILE`, `AU_LOG_ROOT`, `TC_REPORT_RESULTS_ROOT`를 우선 사용합니다.

주요 사용자 파일:

| 용도 | 개발 저장소 | 사용자 배포본 |
| --- | --- | --- |
| 환경 설정 | `products/contrabass/config/env.sh` | `config/contrabass/env.sh` |
| 서비스 구성 | `products/contrabass/config/cb_service_profile.env` | `config/contrabass/cb_service_profile.env` |
| 리소스 ID | `products/contrabass/config/ids/` | `config/contrabass/ids/` |
| 이미지 | `products/contrabass/config/image/` | `config/contrabass/image/` |
| 인증서 | `products/contrabass/config/certs/` | `config/contrabass/certs/` |
| 실행 결과 | `report/runs/contrabass/` | `report/runs/contrabass/` |
| 결과서 | `report/output/` | `report/output/` |

---

## 코드 구조

```text
products/contrabass/
├── main.sh
├── config/
│   ├── env.sh.template
│   ├── env_setup.sh
│   ├── cb_service_profile.env.template
│   ├── ids/
│   ├── image/
│   └── certs/
└── scripts/
    ├── common/
    ├── contrabass/
    │   ├── cb_main.sh
    │   ├── profile/
    │   ├── menu/
    │   ├── create/
    │   └── delete/
    └── sds_plus/
```

| 경로 | 역할 |
| --- | --- |
| `run.sh` | 제품 선택과 결과서 메뉴 |
| `products/contrabass/main.sh` | CONTRABASS·CEPH 진입, 환경 설정, 인증 |
| `scripts/contrabass/cb_main.sh` | CONTRABASS 메인 메뉴 |
| `scripts/contrabass/menu/` | 공급자, 프로젝트, 이미지, 생성·삭제 메뉴 |
| `scripts/contrabass/create/` | 서비스별 생성 테스트 |
| `scripts/contrabass/delete/` | 서비스별 삭제와 잔여 리소스 삭제 |
| `scripts/contrabass/profile/cb_service_profile.sh` | 전체 실행 서비스 구성 |
| `scripts/common/` | HTTP, 폴링, 단계 결과, ID 관리 |
| `scripts/sds_plus/` | CEPH(SDS+) |
| `lib/` | UI, 환경 점검, 로그, 토큰, 경로 계약 |
| `report/` | TC 결과 기록, 훅, 결과서 병합 |
| `tools/report/` | 결과서 생성 바이너리 |

---

## 수정 위치

| 작업 | 위치 |
| --- | --- |
| 서비스 생성·삭제 단계 | `scripts/contrabass/create/`, `scripts/contrabass/delete/` |
| 생성·삭제 메뉴 | `scripts/contrabass/menu/cb_create_menu.sh`, `cb_delete_menu.sh` |
| 메인 메뉴 | `scripts/contrabass/cb_main.sh` |
| 환경 변수 | `config/env.sh.template`, `config/env_setup.sh` |
| 서비스 구성 | `scripts/contrabass/profile/cb_service_profile.sh`, `config/cb_service_profile.env.template` |
| 리소스 ID | `scripts/common/cb_ids_manager.sh` |
| HTTP·폴링 | `scripts/common/cb_step_common.sh` |
| 단계 결과 | `scripts/common/cb_try_step.inc.sh`, `cb_step_report.inc.sh` |
| TC 결과 저장 | `report/tc_report.sh`, `report/hooks/contrabass/` |
| 결과서 병합 | `report/report_merge.sh` |
| 배포본 구성 | `tools/package/build_distribution.sh` |

공통 처리 범위는 HTTP 요청, 응답 코드, 재시도, 폴링, 리소스 상태, PASS/FAIL/SKIP, 결과 요약, 로그, 리포트, 리소스 ID 저장입니다.

---

## 배포본에 포함하지 않는 파일

`tools/package/build_distribution.sh`는 다음 파일을 배포본에 넣지 않습니다.

* `env.sh`
* `cb_service_profile.env`
* `config/ids/`의 기존 ID 파일
* PEM, PFX, 로그
* `docs/*-developer.md`

서비스 구성은 템플릿만 배포합니다. 사용자 최초 실행 시 모든 서비스가 꺼진 `cb_service_profile.env`가 생성됩니다.

결과서 기능은 `tools/report/<os>-<arch>/report_xlsx_fill`, `report_xlsx_merge`가 있어야 배포본 생성이 진행됩니다. 바이너리가 없으면 먼저 `tools/report/build.sh`를 실행합니다.

---

## 배포 전 확인

* 라이선스
* 인증 정보, 내부 Domain, URL, 테스트 계정
* 인증서와 키 파일
* 로그의 프로젝트·리소스 정보
* 개발 저장소의 `env.sh`, 서비스 구성, ID 파일이 배포본에 없는지
