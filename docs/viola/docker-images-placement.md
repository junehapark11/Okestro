# Docker 이미지 배치 안내

시나리오 검증에 필요한 Docker 이미지는 **`products/viola/config/images/docker/`** 경로에 압축 해제하여 배치하세요.

예시 디렉터리 구조:

```text
products/viola/config/images/docker/
├── docs/
│   └── docker-images-placement.md   # 원본 배치 안내 (본 문서는 docs/viola/ 에서 참조)
├── bitnami-mariadb_11.8.2-debian-12-r5.tar
├── bitnami-mariadb_11.8.3-debian-12-r0.tar
├── mariadb_lts-ubi9.tar
├── nginx-custom_v1.0.tar
└── oguzpastirmaci-gpu-burn_latest.tar
```

참고:
- 해당 경로의 `docs/` 파일은 빈 폴더 커밋 유지를 위한 안내 파일입니다.
- 실제 테스트 이미지를 위 구조에 맞게 배치한 뒤 사용하세요.
