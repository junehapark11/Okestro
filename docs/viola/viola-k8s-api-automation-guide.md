## 🖥️ K8S API Automation Test (Viola 3.0.4)

## 📚 목차

- [K8S API Automation Test](#k8s-api-automation-test)
- [사전 준비 사항](#사전-준비-사항)
- [프로젝트 구조](#프로젝트-구조)
- [환경 설정](#환경-설정)
- [실행 방법](#실행-방법)
- [메뉴 흐름](#메뉴-흐름)
- [시나리오 개요](#시나리오-개요)
- [템플릿 사용 안내](#템플릿-사용-안내)
- [cURL 호출/재시도/오류 처리](#curl-호출재시도오류-처리)
- [로그](#로그)
- [jq 사용](#jq-사용)
- [Docker/Helm 이미지 Push](#dockerhelm-이미지-push)
- [Windows/WSL 사용 팁](#windowswsl-사용-팁)

---

## 🖥️ K8S API Automation Test

쿠버네티스(VIOLA) API를 cURL로 자동화하는 테스트 스위트입니다.<br>
대화형 메뉴로 Auth/Bearer 환경 선택, 시나리오별 리소스 생성/삭제, 로그 확인, 환경 변수 실시간 변경을 지원합니다.

---

## 🧩 사전 준비 사항

- **API Automation Test 를 위한 Docker/Helm 이미지**
- Bash 4.x 이상
- curl
- jq 1.6+
- nerdctl, helm(이미지/차트 Push 시)
- Windows는 WSL(Ubuntu 등) 권장

---

## 📁 프로젝트 구조

```
vl_304/
├── main.sh                          # 진입점(환경 선택, 메뉴)
├── config/
│   ├── env.sh.template              # 환경 변수 템플릿(값 포함) → env.sh로 복사
│   ├── ids/                         # 생성된 리소스 식별자(예: ids.env)
│   └── images/                      # Docker/Helm 테스트 이미지 보관 → 검증용 Docker/Helm 이미지를 여기에 배치필요!!
│        ├── docker                  # 시나리오 검증을 위해 필요한 Docker 이미지
│        │   ├── bitnami-mariadb_11.8.2-debian-12-r5.tar
│        │   ├── bitnami-mariadb_11.8.3-debian-12-r0.tar
│        │   ├── mariadb_lts-ubi9.tar
│        │   ├── nginx-custom_v1.0.tar
│        │   └── oguzpastirmaci-gpu-burn_latest.tar
│        └── helm                    # 시나리오 검증을 위해 필요한 Helm 이미지 
│            ├── mariadb-21.0.6.tgz
│            ├── mariadb-21.0.7.tgz
│            └── nginx-15.3.4.tgz
├── scripts/
│   ├── common/                      # 메뉴·curl 래퍼·로깅·타이밍·토큰 등 공통 모듈
│   │   └── vl_token_refresh.sh     # Bearer CLI (lib/token_cli.sh 위임)
│   ├── scenarios/                   # 시나리오별 생성/삭제 스크립트
│   └── biz-cluster-script/           # Biz 클러스터 노드에서 실행(루트 권장)
│       ├── harbor-image-push/       # Docker/Helm 이미지를 Harbor로 push
│       │   ├── docker-image-push.sh
│       │   └── helm-push.sh
│       └── biz-validate/        # 시나리오 후속 검증 스크립트
└── templates/                       # 시나리오별 API 요청 JSON(값 기본 포함)
    ├── s1/                          # 시나리오 1번에서 사용되는 JSON
    ├── s2/                          # 시나리오 2번에서 사용되는 JSON
    ...
```

---

## ⚙️ 환경 설정

0) 자동화 검증을 위한 Docker, Helm 이미지를 CONFIG/IMAGES 경로에 맞게 옮기기  
1) 템플릿 복사 및 기본 환경 설정 (DOMAIN/TOKEN/NAMESPACE 등)  
2) main 실행 후 환경변수 설정(메뉴 102번)  
3) Biz 클러스터에서 Docker/Helm 이미지 이동 및 Push  
4) 인증 환경 선택 및 환경 설정  

자세한 내용은 본 문서의 해당 섹션을 참고하세요.

---

## ▶️ 실행 방법

```bash
./main.sh → 시나리오 선택(생성)         # in bastion server
cd ./scripts/biz-cluster-script/biz-validate  # in Biz Cluster server (후속 검증, root)
./s1_post.sh <namespace>                # 예: ./sN_post.sh bhl-namespace
./main.sh → 시나리오 선택(삭제)         # in bastion server
```

---

## 🧭 메뉴 흐름

환경 선택(Auth/Bearer) → 시나리오 선택(생성/삭제). Tools: 100) 환경 재선택, 101) 로그 확인, 102) 환경 설정 변경.

---

## 🧪 시나리오 개요

| 번호 | 시나리오 | 주요 리소스/행동 |
| --- | --- | --- |
| 1 | 기본 리소스 생성/배포 | ConfigMap, Secret, ServiceAccount, Role·Binding, ResourceQuota, PV·PVC, Deployment, Service |
| 2 | 배치/스케줄 | Job, CronJob, DaemonSet, StatefulSet |
| 3 | 네트워크 검증 | Service, Ingress, TLS Secret, NetworkPolicy |
| 4 | HPA 오토스케일링 | HPA, Deployment, 임계치 설정 |
| 5 | VPA 오토스케일링 | VPA, Deployment |
| 6 | 리소스 백업 | Backup, ScheduleBackup, Restore |
| 7 | 서비스 메시(Istio) | Istio 활성화, DestinationRule, VirtualService, Gateway |
| 8 | 대시보드 확인 | UI Dashboard 확인 |
| 9 | 추가 클러스터 | 클러스터 생성 및 동작 확인 |
| 10 | MariaDB Helm 배포/업그레이드/롤백 | Service-Catalog, Service-Deploy 등 |
| 11 | GPU 부하 테스트 | GPU Pod 동작/부하 확인 |

---

## 📦 템플릿 사용 안내

- `templates/`에 시나리오별 API 요청 JSON이 준비되어 있어 바로 실행 가능합니다.
- 필요한 필드만 환경에 맞게 최소 수정 후 사용하세요.

---

## 🔁 CURL 호출/재시도/오류 처리

- 공통 래퍼: `scripts/common/curl_common.sh`
- Bearer 만료 보호: JWT `exp` 검사, 120초 이하 시 갱신

---

## 🧾 로그

- 경로: `logs/` (생성/삭제/후처리 하위 폴더)
- 감사 로그(옵션): `logs/execution.log` (누적 기록)

---

## 🛠️ jq 사용

`run.sh` 실행 시 `lib/env_check.sh`에서 jq를 검사합니다. 시스템 jq 또는 레포 `tools/jq` 사용.

---

## 🚚 Docker/Helm 이미지 Push

- **Docker**: `scripts/biz-cluster-script/harbor-image-push/docker-image-push.sh` — nerdctl로 load 후 Harbor push
- **Helm**: `scripts/biz-cluster-script/harbor-image-push/helm-push.sh` — .tgz 차트를 Helm OCI로 Harbor push  
사용법: 각 스크립트 `-h` 옵션으로 도움말 확인.

---

## 🪟 Windows/WSL 사용 팁

- WSL(Ubuntu 등) 권장, Windows 경로는 `/mnt/c/...` 형태

---

### 라이선스

내부 테스트 도구로 제공됩니다. 외부 배포 전 라이선스/보안 검토가 필요할 수 있습니다.
