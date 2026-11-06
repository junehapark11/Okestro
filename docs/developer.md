# 개발자 문서

개발 저장소에서 CONTRABASS·VIOLA 자동화를 수정하고 사용자 배포본을 만드는 담당자를 위한 문서입니다. 사용자 실행 절차는 [contrabass-guide.md](contrabass-guide.md), [viola-guide.md](viola-guide.md)를 참고합니다.

이 파일은 사용자 배포본에 포함되지 않습니다.

---

## 1. 배포본 생성

```bash
./tools/package/build_distribution.sh              # 터미널이면 방식을 물어봄
./tools/package/build_distribution.sh --no-image   # 이미지 미포함 (별도 배포)
./tools/package/build_distribution.sh --with-image # 이미지 포함
```

CONTRABASS와 VIOLA를 한 배포본에 함께 담습니다. 배포본 이름은 `lib/VERSION`의 버전을 따릅니다. `lib/VERSION`이 `1.4.0`이면 결과는 `dist/bqa-api-automation-v1.4.0/` 폴더와 `dist/bqa-api-automation-v1.4.0.tar.gz` 압축 파일입니다.

이미지는 두 가지로 배포합니다.

| 방식 | 동작 |
|------|------|
| 미포함 (`--no-image`, 비대화형 기본값) | `config/contrabass/image/`를 비워 둔다. 로컬에 이미지가 있어도 넣지 않는다. |
| 포함 (`--with-image`) | 로컬 파일이 있고 SHA256이 맞으면 그대로 넣는다. 없거나 해시가 다르면 아래 URL에서 받은 뒤 확인한다. |

CONTRABASS 이미지(`bqa-ubuntu240403-bench-v7.qcow2`, 약 1GB)는 GitLab 저장소에 없습니다(`.gitignore`).

| 항목 | 값 |
|------|----|
| 다운로드 URL | `https://d2ak6qz565u48p.cloudfront.net/bqa-ubuntu240403-bench-v7.qcow2` |
| 크기 | 1,025,376,256 bytes |
| SHA256 | `c1224b7966e0a59488ab59747e4d50ec223ac5e323a913c730bf0587bed2c248` |

생성 전에 결과서 바이너리가 있어야 합니다. `tools/report/linux-amd64/`, `linux-arm64/`, `darwin-amd64/`, `darwin-arm64/` 네 폴더에 각각 `report_xlsx_fill`, `report_xlsx_merge`가 필요합니다. 없으면 `tools/report/build.sh`를 먼저 실행합니다.

---

## 2. 배포본 구조

```text
dist/bqa-api-automation-v<버전>/
├── run.sh          # 사용자 진입점, .runtime/run.sh 호출
├── config/
│   ├── contrabass/
│   └── viola/
├── docs/           # 사용자 가이드만 포함
├── logs/
├── report/
│   ├── runs/
│   └── output/
└── .runtime/       # 실행 코드 (lib, products, report, tools)
```

---

## 3. 제외 규칙

| 대상 | 처리 |
| --- | --- |
| `env.sh`, `cb_service_profile.env`, `config/ids/`, `*.pem`, `*.pfx`, `*.log` | 사용자 `config/`와 `.runtime/`에서 모두 제외 |
| `env_setup.sh`, `env_setup_guides.sh`, `*.bak` | 사용자 `config/`에서만 제외. `.runtime/products/`에는 남음 (`main.sh`가 `env_setup.sh`를 읽음) |
| `docs/developer.md` 등 `*-guide.md`가 아닌 파일 | 배포본 `docs/`에 복사하지 않음 (`*-guide.md`만 복사) |
| `config/image/` | `--with-image`일 때만 사용자 `config/`에 포함한다. `.runtime/` 사본은 항상 제거. 미포함 배포는 빈 `config/contrabass/image/`만 만든다 |

서비스 구성 파일(`cb_service_profile.env`)과 `env.sh`는 템플릿만 배포되고, 사용자의 첫 실행 때 생성됩니다.

---

## 4. 경로 계약

`lib/layout.sh`가 코드 위치와 사용자 데이터 위치를 나눕니다. 새 코드는 제품 내부 `config/`를 직접 가정하지 말고 아래 변수를 사용합니다.

| 변수 | 개발 저장소 | 배포본 |
| --- | --- | --- |
| `AU_RUNTIME_ROOT` | 저장소 루트 | `.runtime/` |
| `AU_DATA_ROOT` | 저장소 루트 | 배포본 루트 |
| `CB_CONFIG_DIR` | `products/contrabass/config` | `config/contrabass` |
| `VL_CONFIG_DIR` | `products/viola/config` | `config/viola` |
| `AU_LOG_ROOT`, `AU_RESULTS_ROOT` | `logs/`, `report/` | `logs/`, `report/` |

---

## 5. 수정 위치

| 작업 | 위치 |
| --- | --- |
| CONTRABASS 서비스 생성·삭제 | `products/contrabass/scripts/contrabass/create/`, `delete/` |
| CONTRABASS 메뉴 | `products/contrabass/scripts/contrabass/cb_main.sh`, `menu/` |
| 환경 변수 | `products/contrabass/config/env.sh.template`, `env_setup.sh` |
| 서비스 구성 | `scripts/contrabass/profile/cb_service_profile.sh`, `config/cb_service_profile.env.template` |
| HTTP·폴링·단계 결과·리소스 ID | `products/contrabass/scripts/common/` |
| TC 결과 저장, 결과서 병합 | `report/tc_report.sh`, `report/hooks/`, `report/report_merge.sh` |
| VIOLA | `products/viola/` |
| 배포본 구성 | `tools/package/build_distribution.sh` |

---

## 6. 배포 전 확인

* 개발 저장소의 `env.sh`, 서비스 구성, ID 파일이 배포본에 없는지
* 인증 정보, 내부 Domain·URL, 테스트 계정, 인증서·키 파일이 없는지
* 로그에 프로젝트·리소스 정보가 남아 있지 않은지
* `.runtime/`에 이미지 사본이 없는지
* 포함 배포면 `config/contrabass/image/`의 SHA256이 위 표와 일치하는지, 미포함 배포면 그 폴더에 이미지 파일이 없는지
* 라이선스 표기가 맞는지
