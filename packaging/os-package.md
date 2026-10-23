# OS별 UI 테스트 배포본 만들기

고객사 서버에서 별도 설치 없이 UI 자동화 도구를 실행할 수 있도록 OS별 `.tar.gz` 배포본을 생성합니다. 배포본에는 Node.js, Chromium 및 실행에 필요한 라이브러리가 포함됩니다.

> **빌드 환경: Windows WSL(Ubuntu) 전용**
>
> 캐시 전송·회수(`collect-remote.sh`)와 배포본 생성·전송(`pack-remote.sh`)은
> **Windows의 WSL Ubuntu 환경에서만 진행합니다.**
>
> macOS 터미널 및 Windows PowerShell/CMD에서 직접 실행하는 방식은 지원하지 않습니다.
> 따라서 Mac 사용자도 배포본을 생성해야 한다면 Windows WSL 환경을 이용해야 합니다.
>
> 단, OS별 라이브러리 수집(`collect.sh`)은
> Windows WSL이 아닌 각 AWS Linux 인스턴스에서 실행합니다.

WSL에서 `playwright-ui` 디렉터리로 이동한 뒤 실행합니다.

```text
playwright-ui/          ← 이 위치
├── package.json
└── packaging/
    ├── collect-remote.sh
    ├── pack-remote.sh
    └── os-package.md
```

## 1. 작업 흐름 및 지원 환경


| 순서  | 작업              | 실행 위치       | 최초 수집 | 코드 변경 후 재빌드 |
| --- | --------------- | ----------- | ----- | ----------- |
| 1   | AWS 테스트 인스턴스 시작 | AWS         | O     | O*          |
| 2   | OS별 라이브러리 수집    | 각 AWS 인스턴스  | O     | -           |
| 3   | 수집 결과를 로컬로 가져오기 | Windows WSL | O     | -           |
| 4   | OS별 배포본 생성 및 전송 | Windows WSL | O     | O           |
| 5   | 배포본 실행 확인       | 해당 OS       | O     | O           |


*재빌드 시 인스턴스가 이미 실행 중이라면 별도로 시작할 필요가 없습니다. 로컬에서 배포본만 생성하는 경우에도 인스턴스 시작은 생략할 수 있습니다.*

OS별 캐시 수집(1~3단계)은 담당자가 진행하고, 팀원은 공유된 캐시를 사용합니다. 수집 시점에 따라 라이브러리 버전이 달라지는 것을 방지하기 위해 개별 수집은 지양합니다.

**상황별 수행 범위**

- **최초 수집:** 담당자가 1~5단계를 진행하고 캐시를 공유합니다.
- **공유 캐시로 최초 빌드:** 캐시를 준비한 뒤 4~5단계를 진행합니다.
- **UI 테스트 코드 또는 실행 스크립트만 변경:** 같은 버전을 한 번 전체 조립했다면 `--quick`로 4~5단계를 진행합니다.
- **일반 npm 패키지 변경:** 기존 캐시로 전체 조립해 4~5단계를 진행합니다. `package-lock.json`이 바뀌면 `--quick`는 사용할 수 없습니다. 네이티브 의존성이 추가되면 전체 조립으로 확인합니다.
- **Playwright·Chromium 버전 또는 OS 라이브러리 변경:** 캐시 재수집 필요 여부를 확인한 후 배포본을 다시 생성합니다.
- **기존 캐시로 실행 오류 발생:** 원인을 확인하고 필요하면 해당 OS 캐시를 재수집합니다.



### 지원 OS 및 AWS 인스턴스


| OS            | 묶음 ID       | AWS 인스턴스                |
| ------------- | ----------- | ----------------------- |
| Ubuntu 22.04  | `ubuntu22`  | `tool-test-ubuntu22.04` |
| Rocky Linux 8 | `rocky8`    | `tool-test-rocky8`      |
| RHEL 8        | `rhel8`     | `tool-test-rhel8`       |
| SLES 15 SP7   | `sles15sp7` | `tool-test-sles15`      |


지원 아키텍처는 **x86_64**입니다. Rocky 8과 RHEL 8은 의존성 목록을 공유하지만, 라이브러리는 각 OS에서 별도로 수집합니다.

## 2. OS별 라이브러리 수집

고객사 서버에는 Chromium 실행에 필요한 OS 라이브러리가 없을 수 있습니다. 고객사 서버에 패키지를 추가 설치하지 않고 실행할 수 있도록 **브라우저가 사용하는 라이브러리를 OS별로 미리 수집**합니다.

`collect.sh`는 각 OS의 패키지 저장소에서 필요한 라이브러리를 받아 `packaging/cache/<묶음 ID>/`에 모읍니다. 라이브러리는 인스턴스에 설치하지 않습니다. 같은 기능의 라이브러리도 OS별 파일명과 버전이 다르므로 각각 수집합니다.

**캐시에 저장되는 항목**


| 항목              | 내용                                                            |
| --------------- | ------------------------------------------------------------- |
| `syslib/`       | Chromium 실행에 필요한 공유 라이브러리(`.so`). 그래픽, 입력, 글꼴, NSS 관련 라이브러리 등 |
| `ca-bundle.crt` | HTTPS 연결에 사용하는 OS 인증서 묶음                                      |
| `meta.env`      | 수집 OS와 glibc 버전 정보                                            |


수집 과정에서는 의존성 확인을 위해 Node.js와 Chromium을 임시로 내려받고, 완료 후 임시 파일을 삭제합니다. 
배포본에 포함할 Node.js·Chromium·한글 폰트는 이후 `pack.sh`에서 준비합니다.

Rocky 8과 RHEL 8은 Chromium 실행에 필요한 glibc 버전이 부족할 수 있어 Ubuntu 22.04의 호환 라이브러리를 `syslib/`에 함께 수집합니다.

### 2-1. AWS 인스턴스 시작

AWS에서 해당 OS의 기존 테스트 인스턴스를 **Start**합니다. 새 인스턴스를 생성할 필요는 없습니다.

패키지를 추가 설치하지 않은 기본 OS 환경에서 수집합니다. `collect.sh`는 필요한 파일을 임시 디렉터리(`packaging/.work/`)에 내려받아 처리하고, 완료 후 임시 파일을 삭제합니다. 패키지 목록 갱신(`apt-get update`, `dnf makecache`, `zypper refresh`)은 수집 시 항상 수행합니다.

### 2-2. SSH 접속 키 준비

SSH 접속 키 `playwright-test-key.pem`은 담당자에게 요청하여 전달받은 후, Windows WSL의 홈 디렉터리에 저장합니다.

- 저장 위치: `/home/<WSL 계정>/playwright-test-key.pem`
- 권한 설정:

```bash
chmod 600 ~/playwright-test-key.pem
```

배포본 파일만 로컬에서 만드는 경우에는 SSH 키가 필요하지 않습니다. 인스턴스로 보내는 `pack-remote.sh`를 실행할 때는 이 키가 필요합니다. 키 파일은 Git에 추가하지 않습니다.

### 2-3. 수집용 파일 전송 (Push)

**이 디렉터리**(`playwright-ui`)에서 실행합니다.

```bash
bash packaging/collect-remote.sh push
```

OS별 인스턴스 IP를 입력하면 수집용 파일을 전송하고 각 인스턴스의 `~/collect-src`에 압축 해제합니다. Enter만 입력한 OS는 건너뜁니다. 프로젝트 전체가 아닌 수집에 필요한 파일만 전송합니다.

**주의:** Push를 다시 실행하면 해당 인스턴스의 기존 `~/collect-src`가 삭제됩니다. 수집을 완료한 인스턴스에서는 재실행하지 마세요.

### 2-4. 각 AWS 인스턴스에서 캐시 수집

Push 완료 시 출력된 SSH 명령어로 각 인스턴스에 접속한 후 실행합니다.

```bash
cd ~/collect-src
sudo bash packaging/collect.sh
```

OS는 자동 감지되므로 별도로 입력하지 않습니다. 수집 결과는 인스턴스의 `~/collect-src/packaging/cache/<묶음 ID>/`에 저장됩니다. `syslib/`, `ca-bundle.crt`, `meta.env`가 생성되었는지 확인합니다.

**Rocky 8 / RHEL 8 참고:** 다음과 같은 호환 라이브러리 수집 메시지는 오류가 아닙니다.

```text
==> 호스트 glibc 버전이 Chromium 실행 요구사항보다 낮습니다.
==> Ubuntu 22.04 호환 라이브러리 다운로드: libc6
```



### 2-5. 수집 결과 가져오기 (Pull)

모든 대상 OS에서 수집을 마친 뒤 **이 디렉터리**(`playwright-ui`)에서 실행합니다.

```bash
bash packaging/collect-remote.sh pull
```

Push 시 저장한 IP를 사용합니다. 주소가 바뀌었으면 `y`를 입력해 변경할 IP만 수정하고, 그대로라면 Enter를 누릅니다. 로컬에 같은 OS의 캐시가 있으면 삭제 후 새 캐시로 교체합니다.

**로컬 캐시 구조**

```text
packaging/cache/
├── ubuntu22/
├── rocky8/
├── rhel8/
└── sles15sp7/
```

수집 결과를 모두 가져온 뒤 AWS 인스턴스는 **Stop**합니다. 배포본을 인스턴스로 보낼 때는 해당 인스턴스를 다시 **Start**합니다.

### 2-6. 수집 결과 공유

담당자는 OS별 수집 결과와 `downloads/`를 포함한 `packaging/cache/` 전체를 압축해 팀에 공유합니다. **이 디렉터리**(`playwright-ui`)에서 실행합니다.

```bash
tar -czf os-cache-YYYYMMDD.tar.gz -C packaging cache
sha256sum os-cache-YYYYMMDD.tar.gz
```

생성된 캐시 파일은 Git에 커밋하지 않고 팀에 공유합니다. **공유 위치와 방식은 추후 결정합니다.** 이전 캐시 파일은 재빌드를 위해 보관합니다.

## 3. OS별 배포본 생성 및 전송

**배포본 생성은 Windows WSL(Ubuntu)에서만 진행합니다.** macOS 또는 Windows PowerShell/CMD에서 `pack.sh`를 직접 실행하지 않습니다. AWS 인스턴스에서도 배포본을 생성하지 않습니다.

### 3-1. OS별 캐시 준비

배포본 생성 전 `packaging/cache/`에 OS별 라이브러리 캐시가 있어야 합니다.


| 작업 상황              | 캐시 준비 방법                |
| ------------------ | ----------------------- |
| 캐시 수집 담당자          | 2단계에서 수집한 캐시를 그대로 사용    |
| 다른 팀원의 최초 빌드       | 담당자에게 공유 캐시를 전달받아 압축 해제 |
| UI 테스트 코드 수정 후 재빌드 | 기존 캐시를 그대로 사용           |
| OS별 캐시 갱신          | 담당자에게 갱신된 캐시를 전달받아 교체   |


**공유 캐시를 전달받은 경우에만** 이 디렉터리(`playwright-ui`)에서 압축을 해제합니다.

```bash
tar -xzf os-cache-YYYYMMDD.tar.gz -C packaging
```

`YYYYMMDD`는 전달받은 파일명에 맞게 변경합니다. 캐시가 이미 준비되어 있다면 이 과정을 생략하고 배포본 생성 단계로 진행합니다.

### 3-2. OS별 배포본 생성 및 인스턴스 전송

**이 디렉터리**(`playwright-ui`)에서 실행합니다. `sudo`는 사용하지 않습니다.

```bash
bash packaging/pack-remote.sh
```

SSH 접속에는 2-2에서 준비한 `~/playwright-test-key.pem`을 사용합니다.

**실행 절차**

1. **OS 선택:** 배포본을 생성할 OS를 선택합니다. `1`~`4` 또는 OS 묶음 ID로 개별 선택할 수 있으며, 여러 OS는 공백으로 구분합니다. `5`를 입력하면 전체 OS를 선택합니다. 여러 OS를 선택한 경우 Ubuntu → Rocky → RHEL → SLES 순서로 진행합니다.
2. **IP 입력:** 선택한 OS의 인스턴스 IP를 각각 입력합니다. 캐시 수집 시 저장한 IP는 자동으로 사용하지 않습니다.
3. **배포본 생성 및 전송:** OS별 배포본을 생성하여 `packaging/dist/`에 저장한 후, 해당 인스턴스의 홈 디렉터리로 전송합니다. 인스턴스에 같은 이름의 파일이 있으면 새 파일로 교체합니다.
4. **실행 명령어 안내:** OS별 전송이 완료되면 `▸ 배포본 실행 확인` 항목에 SSH 접속, 압축 해제 및 실행 명령어가 출력됩니다.

**연결 대기 시간:** 인스턴스가 15초 이내에 응답하지 않으면 작업을 중단하며, 이후 OS는 진행하지 않습니다.

OS별 SSH 접속 계정은 Ubuntu `ubuntu`, Rocky `rocky`, RHEL 및 SLES `ec2-user`이며, 출력되는 SSH 명령어에 자동 반영됩니다.

**배포본만 생성하는 경우**

인스턴스로 전송하지 않고 로컬에서 배포본만 생성하려면 이 디렉터리(`playwright-ui`)에서 필요한 OS의 명령어를 실행합니다.

```bash
bash packaging/pack.sh ubuntu22
bash packaging/pack.sh rocky8
bash packaging/pack.sh rhel8
bash packaging/pack.sh sles15sp7
```

필요한 OS만 선택하여 실행하면 됩니다.

**애플리케이션 소스나 실행 스크립트만 바뀐 경우 (`--quick`)**

Node.js, 의존성, OS 캐시, Chromium은 마지막 전체 조립 결과를 그대로 둡니다. 애플리케이션 소스와 실행 스크립트만 다시 담아 압축 파일을 만듭니다. 같은 버전을 한 번 전체 조립해 배포 폴더와 지문이 생긴 뒤에 사용할 수 있습니다. 배포 폴더만 있고 지문이 없거나, `package-lock.json`·Node.js 버전·OS 캐시가 바뀌었거나, 배포 폴더 또는 Chromium이 없으면 실패합니다. `pack-remote.sh --quick`는 이 경우 전송하지 않습니다.

```bash
bash packaging/pack.sh ubuntu22 --quick
bash packaging/pack-remote.sh --quick
```

`pack-remote.sh --quick`는 OS와 IP를 입력받은 뒤 빠른 조립을 하고 인스턴스로 전송합니다.

**이미 만든 오늘자 배포본만 전송하는 경우 (`--send`)**

조립은 하지 않습니다. OS와 IP를 입력받은 뒤 `packaging/dist/`에 있는 오늘 날짜의 압축 파일을 해당 인스턴스로 보냅니다. 그 파일이 없으면 전송하지 않고 중단합니다.

```bash
bash packaging/pack-remote.sh --send
```

**생성 파일** (`1.0.0`은 `package.json`에 설정된 버전, `YYMMDD`는 조립한 날짜의 예시입니다.)

```text
packaging/dist/
├── ui-test-ubuntu22-x64-1.0.0_YYMMDD.tar.gz
├── ui-test-rocky8-x64-1.0.0_YYMMDD.tar.gz
├── ui-test-rhel8-x64-1.0.0_YYMMDD.tar.gz
└── ui-test-sles15sp7-x64-1.0.0_YYMMDD.tar.gz
```

Node.js·patchelf·한글 폰트 다운로드 파일은 `packaging/cache/downloads/`에 보관하여 재사용합니다. 전체 조립에서는 Chromium을 다시 다운로드하여 포함합니다. `--quick`는 마지막 전체 조립에 포함된 Chromium을 그대로 사용합니다.

## 4. 배포본 실행 확인

`pack-remote.sh`에서 출력된 `▸ 배포본 실행 확인` 명령어를 사용하여 해당 인스턴스에서 배포본이 정상적으로 실행되는지 확인합니다.

아래는 RHEL 8 기준 예시입니다. 기존에 압축 해제한 디렉터리가 있다면 삭제한 후 새 배포본을 압축 해제합니다.

```bash
ssh -i ~/playwright-test-key.pem ec2-user@<인스턴스 IP>
sudo rm -rf ~/ui-test-rhel8-x64-1.0.0 && tar -xzf ~/ui-test-rhel8-x64-1.0.0_YYMMDD.tar.gz
cd ~/ui-test-rhel8-x64-1.0.0
./run --self-check
./run
```

실행 중 표시되는 `Skipping host requirements validation logic...` 메시지는 Playwright의 안내 메시지로, 오류가 아닙니다.


| 확인 항목                | 정상 기준            |
| -------------------- | ---------------- |
| `./run --self-check` | `실행 환경 점검 완료` 출력 |
| `./run`              | 환경 설정 화면 표시      |


배포본의 기본 실행 여부만 확인하면 되며, 전체 테스트 시나리오를 수행할 필요는 없습니다.

**실제 테스트 시 참고:** 대상 환경에 맞는 `app/.env`를 준비하고, 이미지 업로드 파일은 `app/product/contrabass/images/`에 배치합니다. 접속 정보·이미지·로그는 배포본에 포함되지 않습니다.

## 5. 주요 파일 및 디렉터리


| 경로                            | 용도                |
| ----------------------------- | ----------------- |
| `packaging/collect-remote.sh` | 수집용 파일 전송 및 캐시 회수 |
| `packaging/collect.sh`        | OS별 라이브러리 수집      |
| `packaging/deps/*.txt`        | OS별 수집 대상 패키지 목록  |
| `packaging/lib/`              | 수집·패키징 공통 코드      |
| `packaging/cache/<묶음 ID>/`    | OS별 수집 캐시         |
| `packaging/cache/downloads/`  | 다운로드 파일 보관 및 재사용  |
| `packaging/pack.sh`           | OS별 배포본 생성        |
| `packaging/pack-remote.sh`    | 배포본 생성 및 인스턴스 전송  |
| `packaging/dist/`             | 생성된 배포본 보관        |
| `./run`                       | 배포본 실행 진입점        |


**Git 관리 제외 디렉터리:** `packaging/cache/`, `packaging/dist/`, `packaging/.work/`