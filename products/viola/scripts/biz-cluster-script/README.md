# biz-cluster-script

Biz 클러스터 노드에서 실행하는 스크립트 모음입니다.  
시나리오 API로 리소스를 생성한 뒤, 해당 리소스의 동작을 확인하거나 Harbor에 이미지/차트를 푸시할 때 사용합니다.

**실행 환경**: Biz 클러스터 노드에서 **root 권한** 실행 권장 (예: `sudo -i` 후 실행).

---

## 폴더 구조

```
biz-cluster-script/
├── README.md              # 본 문서
├── harbor-image-push/     # Harbor 이미지/차트 푸시
│   ├── docker-image-push.sh   # Docker 이미지(tar) → Harbor push
│   └── helm-push.sh           # Helm 차트(.tgz) → Harbor(OCI) push
└── biz-validate/     # 시나리오 사후 검증
    ├── s1_post.sh   # 시나리오 1: 기본 리소스/배포 검증
    ├── s2_post.sh   # 시나리오 2: 배치 잡/스케줄 검증
    ├── s3_post.sh   # 시나리오 3: 네트워크/Ingress 검증
    ├── s4_post.sh   # 시나리오 4: HPA 오토스케일링 검증
    ├── s5_post.sh   # 시나리오 5: VPA 오토스케일링 검증
    ├── s7_post.sh   # 시나리오 7: 서비스 메시 검증
    └── s10_post.sh  # 시나리오 10: MariaDB Helm 배포 검증
```

---

## harbor-image-push

시나리오 수행 **전**에 Biz 클러스터에서 Docker/Helm 아티팩트를 Harbor 레지스트리로 푸시할 때 사용합니다.

| 스크립트 | 용도 |
|----------|------|
| `docker-image-push.sh` | `config/images/docker` 내 `.tar` 이미지를 nerdctl로 load 후 Harbor에 push |
| `helm-push.sh` | `config/images/helm` 내 `.tgz` 차트를 Helm OCI로 Harbor에 push |

- **사전 조건**: `config/env.sh` 설정 완료, `nerdctl`/`helm` 설치, Harbor 계정
- 사용법: 각 스크립트에 `-h` 또는 `--help` 옵션으로 도움말 확인

---

## biz-validate

시나리오 API로 리소스를 생성한 **후**, Biz 클러스터에서 해당 리소스의 동작을 검증하는 스크립트입니다.

- **실행 순서**: Bastion에서 시나리오(생성) 실행 → Biz 클러스터에서 해당 시나리오 번호의 `scenN_post_script.sh` 실행
- **예시**: 시나리오 1 생성 후 `./s1_post.sh <namespace>` 로 배포/PV·PVC/Secret·ConfigMap 등 검증

각 스크립트는 네임스페이스와 필요한 경우 옵션(라벨, 배포명 등)을 인자로 받습니다. 사용법은 스크립트 내 주석 또는 실행 시 출력을 참고하세요.
