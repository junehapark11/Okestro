# 통합 API 자동화

CB·VL 제품의 API 자동화 스크립트를 모아 관리하는 프로젝트입니다.  
공통 모듈(UI, 환경 체크, 토큰 관리 등)을 공유해 유지보수를 쉽게 합니다.

## 폴더 구조

```
automation-unified/
├── products/
│   ├── contrabass/   # Contrabass (CB) API 자동화
│   └── viola/        # VIOLA (VL) K8s API 자동화
├── lib/              # 공통 라이브러리
├── tools/            # jq, curl 등 도구
├── logs/             # 통합 로그 (contrabass/, viola/ 하위)
└── docs/             # 문서
```

## 실행 방법

- **Contrabass**: `cd products/contrabass && ./main.sh`
- **VIOLA**: `cd products/viola && ./main.sh`