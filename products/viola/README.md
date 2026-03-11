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
- [jq 자동 설치](#jq-자동-설치)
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
│   ├── common/                      # 메뉴·curl 래퍼·로깅·타이밍·토큰 등 공통 모듈
│   │   └── vl_token_refresh.sh     # Bearer CLI (lib/token_cli.sh 위임)
│   ├── scenarios/                   # 시나리오별 생성/삭제 스크립트
│   └── script-in-Biz/               # Biz 클러스터 노드에서 실행(루트 권장)
│       ├── docker-image-push.sh     # tar 이미지들을 Harbor로 일괄 push
│       ├── helm-push.sh             # tgz 차트들을 Harbor로 일괄 push
│       └── post-script/             # 시나리오 후속 검증/정리 스크립트
└── templates/                       # 시나리오별 API 요청 JSON(값 기본 포함)
    ├── s1/                          # 시나리오 1번에서 사용되는 JSON
    ├── s2/                          # 시나리오 2번에서 사용되는 JSON
    ├── s3/                          # 시나리오 3번에서 사용되는 JSON
    ├── s4/                          # 시나리오 4번에서 사용되는 JSON
    ├── s5/                          # 시나리오 5번에서 사용되는 JSON
    ├── s6/                          # 시나리오 6번에서 사용되는 JSON
    ├── s7/                          # 시나리오 7번에서 사용되는 JSON
    ├── s9/                          # 시나리오 9번에서 사용되는 JSON
    ├── s10/                         # 시나리오 10번에서 사용되는 JSON
    └── s11/                         # 시나리오 11번에서 사용되는 JSON
```

---

## ⚙️ 환경 설정
0) 자동화 검증을 위한 Docker, Helm 이미지를 CONFIG/IMAGES 경로에 맞게 옮기기
```bash
#pre-con) 자동화 검증을 위한 Docker, Helm 이미지는 별도의 파일(ex. viola_test_image.tar.gz)로 준비된 상태

tar -xzvf viola_test_image.tar.gz  #이미지파일 압축 해제(이미지 파일이름은 다를 수 있음)
mv ./viola_test_image/docker/* config/images/docker/   #docker 이미지를 config/images/docker/경로로 이동
mv ./viola_test_image/helm/* config/images/helm/   #helm 이미지를 config/images/helm/경로로 이동
```

1) 템플릿 복사 및 기본 환경 설정(DOMAIN/TOKEN/NAMESPACE 등 환경에 맞게 수정) - 최초 1회

```bash
cp config/env.sh.template config/env.sh   # in bastion/Biz cluster server
```

2) main 실행 후 환경변수 설정(메뉴 102번)

```bash
./main.sh   # in bastion/Biz cluster server
```

3) Biz 클러스터에서 Docker/Helm 이미지 이동 및 Push

```bash
cd ./scripts/script-in-Biz              # in Biz Cluster server
./docker-image-push.sh
./helm-push.sh                          # 3.0.4에서 사용
```

참고: `scripts/script-in-Biz/` 내 스크립트는 Biz 클러스터 노드에서 root 권한으로 실행하세요.  
예) `sudo -i` 후 실행(해당 노드에 nerdctl/helm 설치 필요).

4) 인증 환경 선택 및 환경 설정

- [100] 환경 재선택(Auth/Bearer)
  - 테스트를 수행할 인증 방식을 선택
- [102] 환경 설정 변경
  - Bearer: `2) USER_ID/USER_EMAIL/Password 변경`에서 Token 최초 발급됨(저장 즉시 자동 갱신 데몬 시작)
    - `4) TOKEN 변경(Auth/Bearer)` 생략 가능함
    - PASSWORD는 로그인 전, 브라우저 개발자 도구 활성화 > 로그인 요청(issue) > Payload의 password를 그대로 입력
  - Auth: `1) Domain 변경 → 4) TOKEN 변경(Auth/Bearer)` 순으로 설정

---

## ▶️ 실행 방법

```bash
./main.sh → 시나리오 선택(생성)         # in bastion server

cd ./scripts/script-in-Biz/post-script  # in Biz Cluster server (후속 검증, root)
./scen1_post_script.sh <namespace>      # 예: ./scenX_post_script.sh bhl-namespace

./main.sh → 시나리오 선택(삭제)         # in bastion server
```

---

## 🧭 메뉴 흐름

```text
[ Flow ]
환경 선택(Auth/Bearer)
  → 시스템 초기화(환경설정, docker/helm 이미지 push etc)
  → 시나리오 선택(생성 / 삭제)

[ Tools ]
100) 환경 재선택
101) 로그 확인
102) 환경 설정 변경
```

환경 설정 변경(102):

- `1) DOMAIN 변경`
  - 입력값에 `/v1/viola/admin/v1/k8s` 접미사가 없으면 자동 부착
  - 저장 직후 `/etc/hosts`에 도메인 추가 여부 확인하여 필요시 `sudo tee`로 등록함
- `2) USER_ID/USER_EMAIL/Password 변경`
  - PASSWORD 저장 시 Bearer 토큰 최초 발급 및 데몬 시작
- `3) NAMESPACE 변경`: 저장 후 즉시 반영
- `4) TOKEN 변경(Auth/Bearer)`
  - Auth: Cookie `TOKEN` 교체
  - Bearer: JWT 또는 쿠키(`accessToken=JWT`) 수동 입력 지원
- `5) X_PROVIDER_ID 변경`
  - `/multi-cluster/nodes` 조회 후 control-plane이 아닌 첫 번째 노드를 Worker로 저장
- `6) IMAGE_REPO 변경`
  - 테스트용 Docker 이미지 레지스트리/네임/태그를 IMAGE_A로 저장

모든 변경은 `config/env.sh`에 저장되며 이후 세션에서 재사용됩니다.

---

## 🧪 시나리오 개요

내부 로깅은 “단계+stepname+(api 종류)” 형식을 따릅니다. 예: `1-1. ConfigMap 생성 및 확인 (post)`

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
| 10 | MariaDB Helm 배포/업그레이드/롤백 | Service-Catalog, Service-Deploy(Deployment, Service 등) |
| 11 | GPU 부하 테스트 | GPU Pod 동작/부하 확인 |

---

## 📦 템플릿 사용 안내

- `templates/`에 시나리오별 API 요청 JSON이 준비되어 있어 바로 실행 가능합니다.
- 필요한 필드만 환경에 맞게 최소 수정 후 사용하세요.

---

## 🔁 CURL 호출/재시도/오류 처리

- 공통 래퍼: `scripts/common/curl_common.sh`
  - 헤더: Cookie(Token), X-Provider-Id(옵션), Content-Type
  - 재시도/타임아웃: MAX_RETRIES, RETRY_DELAY, TIMEOUT_SECONDS
  - 응답 파싱: HTTP_CODE, TIME, 본문(JSON은 jq 요약)
- Bearer 만료 보호
  - 각 API 호출 직전 JWT `exp`를 검사하여 잔여 유효시간이 120초 이하이면 즉시 갱신(`reissue_token`)
  - 데몬이 없거나 대기 중이어도 첫 호출에서 401을 방지(`ensure_valid_bearer_token`)

---

## 🧾 로그

- 경로: `logs/` (생성/삭제/후처리 하위 폴더)
- 감사 로그(옵션): `logs/execution.log` (누적 기록)

---

## 🛠️ jq 자동 설치

1) jq가 있으면 버전/경로만 출력 후 진행  
2) 없으면 apt 시도 → 실패 시 `config/tools` 내 `jq.tar.gz`로 설치

---

## 🚚 Docker/Helm 이미지 Push

### Docker 이미지 일괄 Push

- 스크립트: `scripts/script-in-Biz/docker-image-push.sh`
- 필요: `nerdctl` 설치, Harbor 계정
- 위치/권한: Biz 클러스터 노드에서 root 권한 실행 권장
- Pre-condition 
  - 1. Docker Image, Helm Chart는 별도의 파일로 준비가 필요합니다.
  - 2. `config/images` 내 Docker/Hlem 이미지가 준비 완료된 상태 
  - 3. Biz Cluster에서 `./main.sh` 실행 → `102) 환경 설정 변경`를 통해 repo 환경 설정이 완료된 상태

```bash
# 디렉토리 전체(기본: config/images/docker/*.tar)
bash scripts/script-in-Biz/docker-image-push.sh

# 특정 디렉토리의 tar 전부
bash scripts/script-in-Biz/docker-image-push.sh config/images/docker

# 단일 tar (load 출력 레퍼런스 자동 사용)
bash scripts/script-in-Biz/docker-image-push.sh config/images/docker/playwright.tar

# 단일 tar + 소스 레퍼런스 강제 지정
bash scripts/script-in-Biz/docker-image-push.sh \
  config/images/docker/nginx-custom_v1.0.tar mcp/nginx-custom:v1.0

# 도움말
bash scripts/script-in-Biz/docker-image-push.sh -h
```

- 동작: `nerdctl login` 1회 → 각 tar `nerdctl load` → 출력의 “Loaded image:”에서 레퍼런스 추출 → `<harbor>/library/<name:tag>`로 tag/push
- 환경변수: `HARBOR_USERNAME`(기본 admin), `HARBOR_PASSWORD`(기본 Cloud1234)

### Helm 차트 일괄 Push

- 스크립트: `scripts/script-in-Biz/helm-push.sh`
- 필요: `helm` v3.8+ (OCI 지원), Harbor 계정
- 위치/권한: Biz 클러스터 노드에서 root 권한 실행 권장
- Pre-condition 
  - 1. Docker Image, Helm Chart는 별도의 파일로 준비가 필요합니다.
  - 2. `config/images` 내 Docker/Hlem 이미지가 준비 완료된 상태 
  - 3. Biz Cluster에서 `./main.sh` 실행 → `102) 환경 설정 변경`를 통해 repo 환경 설정이 완료된 상태

```bash
# 디렉토리 전체(기본: config/images/helm/*.tgz → charts 프로젝트)
bash scripts/script-in-Biz/helm-push.sh

# 프로젝트/레지스트리 지정
bash scripts/script-in-Biz/helm-push.sh charts bqa.harbor.okestro.cloud

# 도움말
bash scripts/script-in-Biz/helm-push.sh -h
```

- 동작: `helm registry login --insecure` → 각 `.tgz`를 `helm push oci://<harbor>/<project> --insecure-skip-tls-verify`로 업로드

---

## 🪟 Windows/WSL 사용 팁

- WSL(Ubuntu 등) 권장, Windows 경로는 `/mnt/c/...` 형태
- 네트워크·프록시 제약으로 apt가 제한되면 내부 번들을 사용하세요

---

### 라이선스

내부 테스트 도구로 제공됩니다. 외부 배포 전 라이선스/보안 검토가 필요할 수 있습니다.
