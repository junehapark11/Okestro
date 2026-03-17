# 통합 API 자동화

CB·VL 제품의 API 자동화 스크립트를 모아 관리하는 프로젝트입니다.  
공통 모듈(UI, 환경 체크, 토큰 관리 등)을 공유해 유지보수를 쉽게 합니다.

## 폴더 구조

```
automation-unified/
├── run.sh            # 공용 진입점 (제품 선택 메뉴)
├── lib/              # 공통 라이브러리 (ui, env_check, token 등)
├── logs/             # 통합 로그 (contrabass/, viola/ 하위)
├── docs/             # 문서
├── tools/            # jq, curl 등 도구
└── products/
    ├── contrabass/   # Contrabass (CB) API 자동화
    │   ├── main.sh
    │   ├── config/
    │   └── scripts/
    │       ├── contrabass/   # CB 3.0.4 스크립트
    │       ├── sds_plus/     # Ceph SDS+
    │       └── bf_3.0.4.23/ # BF
    └── viola/        # VIOLA (VL) K8s API 자동화
        ├── main.sh
        ├── config/
        ├── scripts/
        │   ├── scenarios/
        │   ├── common/
        │   └── script-in-Biz/
        └── templates/
```

## 실행 방법

- **통합 메뉴 (권장)**: 프로젝트 루트에서 `./run.sh` → 제품 선택 후 실행
- **제품 직접 실행**: `cd products/contrabass && ./main.sh` 또는 `cd products/viola && ./main.sh`