# Helm 이미지(차트) 배치 안내

시나리오 검증에 필요한 Helm 차트는 **`products/viola/config/images/helm/`** 경로에 압축 해제하여 배치하세요.

예시 디렉터리 구조:

```text
products/viola/config/images/helm/
├── docs/
│   └── helm-images-placement.md   # 원본 배치 안내 (본 문서는 docs/viola/ 에서 참조)
├── mariadb-21.0.6.tgz
├── mariadb-21.0.7.tgz
└── nginx-15.3.4.tgz
```

참고:
- 해당 경로의 `docs/` 파일은 빈 폴더 커밋 유지를 위한 안내 파일입니다.
- 실제 테스트 차트를 위 구조에 맞게 배치한 뒤 사용하세요.
