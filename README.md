# BQA API 자동화 테스트 도구

CONTRABASS · CEPH(SDS+) · VIOLA 제품의 주요 API를 호출해 생성 → 검증 → 삭제까지 자동으로 수행하고, 결과서(xlsx)와 로그를 남기는 Bash 기반 테스트 도구입니다.

- 현재 버전: `lib/VERSION` 기준 **1.4.1**
- 실행 환경: Linux 또는 WSL Ubuntu, Bash 4 이상, curl, jq (없으면 `tools/`의 실행 파일 사용)

---

## 빠른 시작

```bash
./run.sh
```

1. 메인 메뉴에서 제품(CONTRABASS / VIOLA) 선택
2. CONTRABASS는 테스트 대상(CONTRABASS / CEPH(SDS+)) 선택
3. 연결/인증 설정 → 테스트 환경 설정(공급자·프로젝트·Prefix 등)
4. 테스트 리소스 생성 → 결과 확인 → 테스트 리소스 삭제
5. 잔여 리소스 삭제 메뉴로 남은 자원 정리

자세한 절차는 제품별 가이드를 참고하세요.

| 문서 | 내용 |
| --- | --- |
| [docs/contrabass-guide.md](docs/contrabass-guide.md) | CONTRABASS 실행 가이드 |
| [docs/viola-guide.md](docs/viola-guide.md) | VIOLA 실행 가이드 |
| [docs/developer.md](docs/developer.md) | 배포본 생성·구조 (개발자용) |

---

## 지원 범위

| 제품 | 시나리오 |
| --- | --- |
| CONTRABASS | 사전조건(네트워크·이미지·Flavor 등), Nova, Cinder, Swift, Octavia, Barbican, Keystone, 잔여 리소스 일괄 삭제 |
| CEPH (SDS+) | 클러스터, 블록, 파일, 오브젝트, 관리 |
| VIOLA | 생성·삭제 시나리오 |

---

## 폴더 구조

```text
run.sh                     # 공용 진입점 (제품 선택 → products/<제품>/main.sh)
lib/                       # 공통 라이브러리 (UI, HTTP, 토큰 발급·갱신, 버전)
products/
├── contrabass/
│   ├── config/            # 환경 설정 (env.sh는 git 제외)
│   ├── main.sh
│   └── scripts/
│       ├── common/        # 단계 보고·재시도·ids 관리
│       ├── contrabass/    # create / delete / menu
│       └── sds_plus/      # CEPH(SDS+) core / create / delete / menu
└── viola/
    ├── config/
    ├── main.sh
    └── scripts/           # common / scenarios
report/                    # TC 레지스트리(tc_registry), 결과서
tools/                     # jq·curl 실행 파일, 결과서 생성 도구, 배포본 빌드
docs/                      # 사용자·개발자 문서
```

---

## 동작 방식

- **인증**: BootFactory 토큰 발급(`/v1/bootfactory/api/token/issue`) 후 만료 전 자동 갱신. CMP Cookie 방식도 지원.
- **단계 실행**: 각 API 호출을 TC ID(`INT-CON-xxx`)·AT ID(`AT-CON-xxx`) 단위 단계로 실행하고 PASS / FAIL / SKIP을 기록.
- **자원 이름**: `{Prefix}{종류}-{YYMMDDHHmm}` 규칙으로 생성, 생성한 ID는 ids 파일에 저장해 삭제 단계에서 사용.
- **결과**: 실행 로그는 `logs/`, 결과서(xlsx)는 `report/`에 저장.

---

## 버전 관리

```bash
./lib/bump-version.sh {major|minor|patch} "변경 요약"
```
