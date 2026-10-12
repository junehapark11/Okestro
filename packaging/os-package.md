# OS별 UI 테스트 배포본 만들기

고객사 서버에서 별도 설치 없이 UI 자동화 도구를 실행할 수 있도록 OS별 `.tar.gz` 파일을 만듭니다. 배포본에는 Node.js, Chromium, 실행에 필요한 라이브러리가 포함됩니다.

## 1. 전체 작업 흐름

| 순서 | 작업 | 실행 위치 | 최초 빌드 | 테스트 코드 수정 후 재빌드 |
| --- | --- | --- | :---: | :---: |
| 1 | AWS 테스트 인스턴스 시작 | AWS | O | - |
| 2 | OS별 라이브러리 수집 | 각 AWS 인스턴스 | O | - |
| 3 | 수집 결과를 로컬로 가져오기 | 로컬 PC | O | - |
| 4 | OS별 배포본 생성 | 로컬 WSL | O | O |
| 5 | 배포본 실행 확인 | 해당 OS | O | O |

캐시 수집(1~3단계)은 담당자 1명이 진행하고, 그 결과를 팀이 함께 사용합니다. 각자 다시 수집하면 수집 시점에 따라 라이브러리 버전이 달라질 수 있습니다.

상황에 따라 진행할 단계는 다음과 같습니다.

- 처음 만들 때 담당자는 1~5단계를 진행하고, 수집한 캐시를 팀에 공유합니다.
- 다른 팀원은 공유된 캐시를 받은 뒤 4~5단계만 진행합니다.
- UI 테스트 코드만 바뀌었으면 4~5단계만 진행합니다. 공유된 캐시는 그대로 씁니다.
- Chromium이나 Playwright 버전, 필요한 OS 라이브러리가 바뀌었으면 담당자가 1~3단계부터 다시 진행하고, 공유 캐시를 교체합니다.

### 지원 OS와 AWS 인스턴스

| OS | 묶음 ID | AWS 인스턴스 |
| --- | --- | --- |
| Ubuntu 22.04 | `ubuntu22` | `tool-test-ubuntu22.04` |
| Rocky Linux 8 | `rocky8` | `tool-test-rocky8` |
| RHEL 8 | `rhel8` | `tool-test-rhel8` |
| SLES 15 SP7 | `sles15sp7` | `tool-test-sles15` |

지원 아키텍처는 **x86_64**입니다. Rocky 8과 RHEL 8은 의존성 목록을 공유하지만, **라이브러리는 각각의 OS에서 따로 수집**합니다.

## 2. OS별 라이브러리 수집 — 담당자, 최초 또는 의존성 변경 시

### 2-1. AWS 인스턴스 시작

AWS에서 필요한 OS의 기존 인스턴스를 **Start**합니다. 새 인스턴스를 만들 필요는 없습니다.

이 인스턴스는 해당 OS 기본 설치만 되어 있습니다. 
`apt install`, `dnf install`, `zypper install`로 패키지를 더 넣지 않은 상태에서 수집합니다.

**인스턴스 오염 방지 원칙**

- Node.js, Chromium, OS 라이브러리는 인스턴스에 설치하지 않습니다.
- `collect.sh`는 이 파일들을 임시 폴더(`packaging/.work/`)에 받아 풀고, 수집이 끝나면 그 폴더를 삭제합니다.
- `collect.sh`가 OS에 하는 작업은 패키지 목록 갱신(`apt-get update`, `dnf makecache`, `zypper refresh`)뿐입니다.

### 2-2. 수집용 파일 준비 — 로컬 PC

저장소 **루트 디렉터리**에서 아래 명령을 실행합니다.

```bash
tar -czf collect-src.tar.gz \
  package.json \
  package-lock.json \
  packaging/collect.sh \
  packaging/lib/common.sh \
  packaging/lib/elf.cjs \
  packaging/lib/extract-package.cjs \
  packaging/deps
```

생성된 `collect-src.tar.gz`를 각 AWS 인스턴스에 전달하며, 모든 인스턴스가 이 같은 파일을 사용합니다.
프로젝트 전체를 옮길 필요는 없습니다.

### 2-3. 각 AWS 인스턴스에서 수집

인스턴스에 접속한 뒤 `collect-src.tar.gz`가 있는 위치에서 실행합니다.

```bash
mkdir -p ~/playwright-ui
tar -xzf collect-src.tar.gz -C ~/playwright-ui
cd ~/playwright-ui
sudo bash packaging/collect.sh
```

OS 이름은 입력하지 않습니다. 스크립트가 실행 중인 OS를 감지합니다.

**수집 결과 확인**

| OS | 생성되는 폴더 |
| --- | --- |
| Ubuntu 22.04 | `packaging/cache/ubuntu22/` |
| Rocky 8 | `packaging/cache/rocky8/` |
| RHEL 8 | `packaging/cache/rhel8/` |
| SLES 15 SP7 | `packaging/cache/sles15sp7/` |

각 폴더에 `syslib/`, `ca-bundle.crt`, `meta.env`가 있는지 확인합니다.

Rocky 8과 RHEL 8에서는 glibc 버전이 낮을 경우 Ubuntu 22.04의 호환 라이브러리를 함께 수집합니다. **이 안내는 오류가 아닙니다.**

```text
==> 호스트 glibc 버전이 Chromium 실행 요구사항보다 낮습니다.
==> Ubuntu 22.04 호환 라이브러리 다운로드: libc6
```

### 2-4. 수집 결과를 로컬 PC로 가져오기

**AWS 인스턴스에서** 해당 OS 캐시를 압축합니다. 아래 예시는 RHEL 8입니다.

```bash
cd ~/playwright-ui
tar -czf ~/rhel8-cache.tar.gz -C packaging/cache rhel8
```

**로컬 PC에서** 파일을 내려받습니다. 접속 계정과 주소는 실제 AWS 접속 정보로 바꿉니다.

```bash
scp <접속계정>@<인스턴스주소>:~/rhel8-cache.tar.gz .
```

그다음 **로컬 저장소 루트에서** 압축을 풉니다.

```bash
mkdir -p packaging/cache
tar -xzf rhel8-cache.tar.gz -C packaging/cache
```

다른 OS도 `rhel8`을 해당 묶음 ID로 바꿔 동일하게 진행합니다. 최종 폴더 구조는 다음과 같아야 합니다.

```text
packaging/cache/
├── ubuntu22/
├── rocky8/
├── rhel8/
└── sles15sp7/
```

> 위 `scp` 예시는 SSH로 직접 접속할 수 있을 때 사용합니다. 접속 방식이 다르면 회사에서 사용하는 파일 전송 방법으로 같은 캐시 압축 파일을 가져오면 됩니다.

수집이 끝난 AWS 인스턴스는 **Stop**합니다.

### 2-5. 수집 결과 공유

담당자는 지원 OS 캐시가 모두 모인 뒤, 저장소 루트에서 캐시 전체를 하나의 파일로 묶습니다. 이 파일은 git에 커밋하지 않고 GitHub Release에 첨부합니다. 릴리스 설명에는 수집일과 SHA-256을 적고, 이전 캐시 파일은 남겨 둡니다.

```bash
tar -czf ui-test-os-cache-YYYYMMDD.tar.gz -C packaging cache
sha256sum ui-test-os-cache-YYYYMMDD.tar.gz
```

`downloads/`에는 Node.js, patchelf, 한글 폰트 파일이 들어 있으므로 함께 공유합니다.

## 3. OS별 배포본 생성 — 최초 및 재빌드 공통

배포본은 **로컬 WSL**의 저장소 루트에서 만듭니다.
AWS 인스턴스에서는 `pack.sh`를 실행하지 않습니다.

공유받은 캐시 파일을 저장소 루트에서 풉니다. `YYYYMMDD`는 릴리스에 첨부된 파일명에 맞춥니다.

```bash
tar -xzf ui-test-os-cache-YYYYMMDD.tar.gz -C packaging
```

```bash
bash packaging/pack.sh ubuntu22
bash packaging/pack.sh rocky8
bash packaging/pack.sh rhel8
bash packaging/pack.sh sles15sp7
```

필요한 OS만 만들 경우 해당 명령 한 줄만 실행해도 됩니다.

> **참고: macOS 사용자**
>
> macOS에서는 `pack.sh`가 바로 동작하지 않습니다. Docker Desktop으로 x86_64 Linux 컨테이너를 띄워 저장소 루트에서 실행합니다.
>
> ```bash
> docker run --rm -it --platform linux/amd64 -v "$PWD":/work -w /work ubuntu:22.04 \
>   bash -c "apt-get update && apt-get install -y curl xz-utils ca-certificates && bash packaging/pack.sh ubuntu22"
> ```
>
> - 다른 OS는 마지막의 `ubuntu22`를 해당 묶음 ID로 바꿉니다.
> - Apple Silicon Mac은 x86_64를 에뮬레이션하므로 느립니다.
> - 위 명령은 macOS 환경에서 아직 검증하지 않은 참고용입니다.

**생성 파일** (`1.0.0`은 `package.json`의 버전 예시)

```text
packaging/dist/ui-test-ubuntu22-x64-1.0.0.tar.gz
packaging/dist/ui-test-rocky8-x64-1.0.0.tar.gz
packaging/dist/ui-test-rhel8-x64-1.0.0.tar.gz
packaging/dist/ui-test-sles15sp7-x64-1.0.0.tar.gz
```

Node.js·patchelf·한글 폰트 다운로드 파일은 `packaging/cache/downloads/`에 남아 재사용됩니다. Chromium은 조립 시 패키지에 포함하도록 다시 받습니다.

## 4. 배포본 실행 확인

생성한 tar를 **해당 OS의 테스트 서버**로 옮긴 뒤 확인합니다. 아래는 RHEL 8 예시입니다.

```bash
tar -xzf ui-test-rhel8-x64-1.0.0.tar.gz
cd ui-test-rhel8-x64-1.0.0
./run --self-check
./run
```

| 확인 항목 | 정상 기준 |
| --- | --- |
| `./run --self-check` | `실행 환경 점검 완료` 출력 |
| `./run` | 환경 설정 화면 표시 |

전체 테스트 시나리오를 실행할 필요는 없습니다.

실제 테스트에 사용할 때는 대상 환경에 맞게 `app/.env`를 준비합니다. 이미지 업로드 파일은 `app/product/contrabass/images/`에 넣습니다. 접속 정보·이미지·로그는 배포 tar에 포함되지 않습니다.

## 5. 파일·디렉터리 역할

| 경로 | 용도 |
| --- | --- |
| `packaging/collect.sh` | 현재 OS에서 필요한 라이브러리 수집 |
| `packaging/deps/*.txt` | OS별 수집 대상 패키지 목록 |
| `packaging/lib/` | 수집·패키징에 사용하는 공통 코드 |
| `packaging/cache/<묶음 ID>/` | OS별 수집 결과 보관 |
| `packaging/cache/downloads/` | 조립에 필요한 다운로드 파일 재사용 |
| `packaging/pack.sh` | 배포 tar 생성 |
| `packaging/dist/` | 완성된 배포 tar 보관 |
| `./run` | 배포본의 실행 진입점 |

**Git에 올리지 않는 폴더:** `packaging/cache/`, `packaging/dist/`, `packaging/.work/`

팀이 함께 쓰는 캐시는 `ui-test-os-cache-YYYYMMDD.tar.gz`로 GitHub Release에 첨부합니다.
