# VIOLA K8s API 자동화 테스트 실행 가이드

> **문서 범위**
>
> 이 문서는 `automation-unified` 저장소의 `products/viola/` 자동화에 대한
> **VIOLA 테스트 실행 방법**을 안내합니다.
>
> 문서에 표시된 파일 경로는 별도 표기가 없는 경우
> `products/viola/`를 기준으로 한 상대 경로입니다.

VIOLA K8s API 자동화 테스트는 쿠버네티스 관련 VIOLA API를 cURL로 호출하여 검증하는 Bash 테스트 도구입니다.

Deploy 서버에서 시나리오 Create·Delete를 수행하고, Biz 클러스터에서 Harbor 이미지 push와 API Post 검증을 수행합니다. 테스트가 끝나면 시나리오 Delete 또는 잔여 리소스 삭제로 환경을 정리할 수 있습니다.

---

## 목차

* [1. 가이드 대상](#1-가이드-대상)
* [2. 실행 전 주의사항](#2-실행-전-주의사항)
* [3. 사전 준비](#3-사전-준비)
* [4. 실행 전 체크리스트](#4-실행-전-체크리스트)
* [5. 빠른 시작](#5-빠른-시작)
* [6. 단계별 실행 가이드](#6-단계별-실행-가이드)

  * [6.1 자동화 실행](#61-자동화-실행)
  * [6.2 제품 선택](#62-제품-선택)
  * [6.3 연결 및 인증 설정](#63-연결-및-인증-설정)
  * [6.4 테스트 환경 설정](#64-테스트-환경-설정)
  * [6.5 메인 메뉴 진입](#65-메인-메뉴-진입)
  * [6.6 통합 파이프라인 — Harbor push](#66-통합-파이프라인--harbor-push)
  * [6.7 시나리오 리소스 생성](#67-시나리오-리소스-생성)
  * [6.8 API Post 검증](#68-api-post-검증)
  * [6.9 시나리오 리소스 삭제](#69-시나리오-리소스-삭제)
  * [6.10 잔여 리소스 정리](#610-잔여-리소스-정리)
* [7. 실행 결과 해석](#7-실행-결과-해석)
* [8. 문제 발생 시 확인사항](#8-문제-발생-시-확인사항)
* [9. 메뉴 안내](#9-메뉴-안내)
* [10. 시나리오 개요](#10-시나리오-개요)
* [11. 전체 실행 순서](#11-전체-실행-순서)
* [12. 로그 확인](#12-로그-확인)
* [13. 테스트 종료 체크리스트](#13-테스트-종료-체크리스트)
* [14. 프로젝트 구조](#14-프로젝트-구조)
* [15. 코드 수정 시 참고](#15-코드-수정-시-참고)

---

# 1. 가이드 대상

이 문서는 VIOLA 테스트 환경에서 API 자동화 테스트를 수행하는 사용자를 위한 가이드입니다.

다음 작업을 수행할 때 참고하세요.

* VIOLA K8s API의 정상 동작 확인
* 시나리오별 리소스 생성·Post 검증·삭제
* 고객사 요구사항(Helm, GPU, StorageClass)에 맞춘 일괄 실행
* 테스트 결과 및 로그 확인
* 테스트 종료 후 잔여 리소스 확인 및 정리

스크립트 수정, 시나리오 추가 또는 공통 모듈 변경이 필요한 경우에는 문서 하단의 [코드 수정 시 참고](#15-코드-수정-시-참고)를 확인하세요.

---

# 2. 실행 전 주의사항

> ⚠️ **반드시 테스트 전용 환경·Namespace에서 실행하세요.**

자동화를 실행하면 대상 Namespace에 다음과 같은 리소스가 실제로 생성될 수 있습니다.

* ConfigMap, Secret, RBAC, Quota
* PV / PVC, Deployment, Service, Ingress
* Job, CronJob, DaemonSet, StatefulSet
* HPA, VPA
* Istio 관련 리소스 (DestinationRule, VirtualService, Gateway 등)
* Helm / CSI 기반 MariaDB 배포
* GPU Pod
* 스케줄 백업·복원 관련 리소스

## 주요 주의사항

* 운영 Namespace에서는 실행하지 마세요.
* Namespace는 VIOLA(또는 포털)에서 **미리 생성**해 두어야 합니다. 자동화가 Namespace를 대신 만들어 주지 않습니다.
* Deploy 서버에 테스트 tool·검증 이미지를 반입한 뒤 파이프라인을 실행하세요.
* 테스트 종료 후 시나리오 Delete 또는 `[103]` 잔여 리소스 삭제를 수행하세요.
* Create부터 Delete가 끝날 때까지 Domain·Namespace·인증 정보를 바꾸지 않는 것을 권장합니다.
* 비밀번호, Cookie 및 Access Token은 로그, 메신저 또는 이슈에 첨부하지 마세요.

---

# 3. 사전 준비

| 구분 | 준비 내용 |
| --- | --- |
| 실행 환경 | Linux 또는 WSL Ubuntu |
| 비권장 환경 | Windows 기본 명령 프롬프트 또는 PowerShell |
| 필수 도구 (Deploy) | Bash 4 이상, curl, jq |
| 파이프라인 | rsync (Deploy → Biz 파일 전송) |
| Biz 전용 | nerdctl, helm (Harbor push) |
| VIOLA 환경 | API 접근이 가능한 Domain, 사전 생성된 Namespace |
| 인증 방식 | CMP Cookie 또는 BootFactory Bearer Token |
| 검증 파일 | Deploy 서버에 테스트 tool(tar/zip), Docker/Helm 검증 이미지 반입 |
| Biz 접근 | Deploy에서 Biz master 노드로의 SSH |

`./run.sh` 실행 시 필수 도구를 확인하며, 필요한 경우 자동 설치를 시도합니다.

---

# 4. 실행 전 체크리스트

테스트를 시작하기 전에 아래 항목을 확인하세요.

* [ ] 테스트 대상 Domain에 접속할 수 있다.
* [ ] 사용할 인증 방식이 Cookie인지 Bearer Token인지 확인했다.
* [ ] 대상 Namespace를 미리 생성했다.
* [ ] Deploy 서버에 테스트 tool·검증 이미지를 반입했다.
* [ ] Deploy에서 Biz 서버로 SSH 접속이 가능하다.
* [ ] Helm / GPU / CSI(StorageClass) 사용 시 대상 클러스터 지원 여부를 확인했다.
* [ ] 테스트 종료 후 삭제 작업까지 수행할 수 있다.

---

# 5. 빠른 시작

처음 사용하는 경우 아래 순서대로 진행하세요.

```text
① 레포 루트에서 ./run.sh 실행
② [2] VIOLA 선택
③ 인증 방식 선택 (Cookie / Bearer)
④ 환경 설정 (Domain, Namespace 등)
⑤ [p] 통합 파이프라인 → 1) Harbor push
⑥ 시나리오 Create
⑦ [p] 통합 파이프라인 → 2) API Post 검증
⑧ 시나리오 Delete
⑨ [103] 잔여 리소스 확인·정리
⑩ [102] 로그 확인 및 테스트 종료
```

여러 시나리오를 연속으로 수행할 때는 다음을 권장합니다.

```text
[p] Harbor push
→ [b] 일괄 실행 (create → post → delete)
→ [103] 잔여 리소스 확인
→ [102] 로그 확인
```

개별 시나리오 메뉴는 특정 시나리오만 다시 실행하거나 실패 항목을 재현할 때 사용하세요.

---

# 6. 단계별 실행 가이드

## 6.1 자동화 실행

레포 루트(`automation-unified/`)에서 아래 명령으로 실행합니다.  
제품 스크립트는 직접 실행하지 말고, 반드시 `run.sh`를 통해 실행하세요.

```bash
./run.sh
```

최초 실행 시 다음 파일이 자동으로 생성됩니다.

```text
config/env.sh.template
→ config/env.sh
```

`config/env.sh`에는 연결, 인증 및 테스트 환경 설정 정보가 저장됩니다.

---

## 6.2 제품 선택

`./run.sh` 실행 후 다음을 선택합니다.

```text
[2] VIOLA
```

제품 선택 메뉴의 주요 항목은 다음과 같습니다.

* `[1]` CONTRABASS
* `[2]` VIOLA
* `[0]` 종료하기

본 가이드에서는 VIOLA를 선택합니다.

---

## 6.3 연결 및 인증 설정

VIOLA 진입 후 인증 방식을 선택합니다.

| 인증 방식 | 대상 환경 | 사용 정보 |
| --- | --- | --- |
| Cookie 기반 인증 `[1]` | CMP | `AUTH_COOKIE` 기반 인증 |
| Bearer Token 인증 `[2]` | BootFactory | `ACCESS_TOKEN` 기반 인증 |

### Cookie

```text
[1] Cookie 기반 인증 (CMP)
```

Cookie 모드에서는 별도의 토큰 데몬을 사용하지 않습니다.

### Bearer Token

```text
[2] Bearer Token 인증 (Bootfactory)
```

Bearer Token 모드에서는 토큰 데몬을 통해 토큰을 발급·갱신합니다.  
토큰 관련 로그는 레포 루트 `logs/token_viola.log`에 기록됩니다.

이미 저장된 인증 정보가 있고 이전에 선택한 인증 방식과 같으면 **새로운 설정 적용** / **기존 설정 유지**를 선택할 수 있습니다.  
인증 방식을 바꾸면 이전 방식의 자격 증명과 클러스터·네임스페이스·이미지 값을 비우고, 환경 설정을 다시 진행합니다.

인증 방식 변경이 필요하면 메인 메뉴의 다음 항목을 사용합니다.

```text
[100] 환경 재선택 (Auth / Bearer)
```

### 완료 기준

* 인증 정보가 `config/env.sh`에 저장되었다.
* 인증 오류 없이 환경 설정 또는 메인 흐름으로 진행되었다.

---

## 6.4 테스트 환경 설정

인증 선택 후 환경 설정 마법사에서 Domain, Namespace 등을 입력합니다.  
이후 변경은 메인 메뉴에서 다음을 사용합니다.

```text
[101] 환경 설정 변경
```

### 주요 설정 항목

| 항목 | 설명 |
| --- | --- |
| DOMAIN | VIOLA API Domain (`http(s)://` 입력, 경로 suffix 자동 보정) |
| AUTH_COOKIE / 계정 | Cookie 또는 Bearer 계정 정보 |
| NAMESPACE | 테스트 대상 Namespace (**사전 생성 필요**) |
| X_PROVIDER_ID | Provider ID |
| IMAGE_REPO | Harbor 등 이미지 저장소 |

Biz SSH 정보와 tool/이미지 경로는 환경 마법사가 아니라 **`[p]` 파이프라인 실행 시** 입력되어 `config/env.sh`에 저장됩니다.

### Namespace 안내

일반적으로 포털 또는 VIOLA에서 Namespace를 먼저 생성한 뒤, 자동화에서 해당 Namespace를 지정합니다.  
미리 제공되는 공용 테스트 Namespace가 있다고 가정하지 말고, 본인이 준비한 Namespace를 사용하세요.

> ⚠️ 운영 Namespace를 선택하지 않도록 주의하세요.

### 완료 기준

* Domain·Namespace가 현재 설정에 정상 표시된다.
* 메인 메뉴의 테스트 환경 정보에 VERSION / DOMAIN / NAMESPACE가 보인다.

---

## 6.5 메인 메뉴 진입

환경 설정이 끝나면 VIOLA 메인 메뉴로 진입합니다.

화면에 다음이 표시됩니다.

* VERSION / DOMAIN / NAMESPACE
* 권장 수행 방법 (tool 반입 → 환경 설정 → Harbor push → Create → Post → Delete)
* 시나리오·파이프라인·일괄 실행·관리자 메뉴

---

## 6.6 통합 파이프라인 — Harbor push

시나리오 Create 전에 Harbor에 검증 이미지를 push해야 하는 경우 다음을 실행합니다.

```text
[p] 통합 파이프라인
→ 1) Docker, Helm 이미지 ➜ Harbor push
```

### 사전 조건

* Deploy 서버에 테스트 tool(tar/zip)·검증 이미지 반입 완료
* Deploy → Biz SSH 가능

### 진행 개요

| 단계 | 내용 |
| --- | --- |
| pre-condition | Deploy tool·이미지 반입 및 Biz SSH 확인 |
| 입력 | Biz SSH (IP, user, port), tool/이미지 경로 → `config/env.sh` 저장 |
| 파일 이동 | Deploy → Biz로 tool·이미지 전송 (rsync), Biz에 배치 |
| Harbor push | Biz에서 Docker / Helm 이미지를 Harbor repository에 push |

Biz 측 자동화 tool 루트 기본값은 `/tmp/bqa` (`BIZ_TOOL_ROOT`)입니다.  
Harbor push 소스는 Biz의 `config/images/docker/*.tar`, `config/images/helm/*.tgz` 경로를 사용합니다.

### 완료 기준

* Harbor push가 오류 없이 완료되었다.
* 이후 시나리오에서 사용할 이미지가 repository에 존재한다.

---

## 6.7 시나리오 리소스 생성

메인 메뉴에서 시나리오 번호를 선택한 뒤 Create를 실행합니다.

```text
[시나리오 번호]
→ [1] 리소스 생성 (Create)
```

| 메뉴 | 설명 |
| --- | --- |
| `[1]`~`[6]`, `[9]`~`[11]` | 스크립트 제공 시나리오 Create / Delete |
| `[7]`, `[8]`, `[12]` | UI 수동 확인 (자동화 스크립트 미제공) |
| `[abn]` | 비정상 dataset TC |

생성 중 발급된 리소스 ID는 `config/ids/` 아래 시나리오별 파일에 기록됩니다.

처음 여러 시나리오를 한 번에 돌릴 때는 `[b] 일괄 실행`을 권장합니다.  
개별 메뉴는 특정 시나리오만 테스트하거나 실패를 재현할 때 사용하세요.

---

## 6.8 API Post 검증

Create가 끝난 뒤 Biz 클러스터에서 실제 리소스 상태를 검증합니다.

```text
[p] 통합 파이프라인
→ 2) API Post 검증
```

Deploy 서버에서 Biz의 `biz-validate/sN_post.sh`를 원격 실행합니다.  
시나리오 번호를 입력하면 해당 post 스크립트가 실행됩니다.

### Post 지원 시나리오

| 지원 | 시나리오 |
| --- | --- |
| Post 있음 | S01~S06, S09, S11, abn |
| Post 없음 | S10 (GPU) — Create/Delete만 수행, 일괄 실행 시 post는 SKIP |

abn post도 파이프라인에서 실행할 수 있습니다 (`s_abn_post.sh`).

---

## 6.9 시나리오 리소스 삭제

테스트가 끝나면 시나리오 메뉴에서 Delete를 실행합니다.

```text
[시나리오 번호]
→ [2] 리소스 삭제 (Delete)
```

일괄 실행(`[b]`)을 사용한 경우 create → post → delete가 시나리오마다 연속으로 수행됩니다.

삭제가 실패한 경우 다음 순서로 확인하세요.

1. 실패한 시나리오와 TC 번호 확인
2. 오류 정보·삭제 로그 확인
3. VIOLA / 클러스터에서 실제 리소스 상태 확인
4. 필요 시 해당 시나리오 Delete 재실행
5. 이후 `[103]` 잔여 리소스 삭제

---

## 6.10 잔여 리소스 정리

시나리오 Delete 후에도 리소스가 남아 있을 때 다음 메뉴를 사용합니다.

```text
[103] 잔여 리소스 전체 삭제
```

`scripts/scenarios/delete/all_scenarios_delete.sh`를 통해 저장된 ID 기반으로 잔여 리소스를 정리합니다.

잔여 삭제는 개별 시나리오 Delete를 대신하는 기능이 아닙니다.

```text
시나리오 Delete (또는 [b] 일괄)
→ 실패 항목 재삭제
→ [103] 잔여 리소스 전체 삭제
```

---

# 7. 실행 결과 해석

## 상태별 의미

| 결과 | 의미 | 사용자가 수행할 작업 |
| --- | --- | --- |
| PASS | API 요청과 후속 검증이 정상 완료됨 | 다음 단계 진행 |
| FAIL | API 요청 실패 또는 상태가 기대와 다름 | 오류 정보 및 로그 확인 |
| SKIP | 선행조건 부족·post 미지원 등으로 실행하지 않음 | 선행 FAIL 또는 시나리오 특성 확인 |
| OK / FAIL / SKIP (일괄) | `[b]` manifest 요약 상태 | `config/ids/batch/manifest.tsv` 확인 |

시나리오 단계 로그에는 `✅ PASS` / `❌ FAIL` 형식으로 표시됩니다.  
일괄 실행(`[b]`)은 시나리오별 create·post·delete 결과를 OK / FAIL / SKIP으로 집계합니다.  
create 일부 실패가 있어도 post·delete는 계속 진행될 수 있습니다.

## FAIL 발생 시 확인 순서

```text
① 실패한 시나리오·TC 번호 확인
② 화면 오류 메시지 확인
③ Create / Delete / Post / Pipeline 로그 확인
④ VIOLA·클러스터에서 실제 리소스 상태 확인
⑤ 필요하면 해당 시나리오만 재실행
```

---

# 8. 문제 발생 시 확인사항

## 인증 실패

* Domain 주소가 올바른지
* Cookie 또는 계정 정보가 만료되지 않았는지
* Bearer Token 발급이 가능한지
* 대상 환경에 네트워크로 접근할 수 있는지

## Namespace / 환경 설정 오류

* Namespace를 미리 생성했는지
* `[101]`에서 NAMESPACE가 올바르게 저장되었는지
* Provider ID·IMAGE_REPO가 대상 환경과 맞는지

## Harbor push / 파이프라인 실패

* Deploy에 tool·이미지 파일이 반입되었는지
* Biz SSH (IP, user, port)가 올바른지
* Biz에 nerdctl·helm이 설치되어 있는지
* `BIZ_TOOL_ROOT` 및 `config/images/` 배치가 정상적인지

## Create / Delete 실패

* Namespace 쿼터·권한·클러스터 상태
* Harbor 이미지가 push·참조 가능한지
* Helm / GPU / CSI 요구사항이 환경에 맞는지
* 선행 시나리오·공통 리소스 의존성

## Post 검증 실패 또는 SKIP

* Create가 성공했는지
* 해당 시나리오에 post 스크립트가 있는지 (S10은 없음)
* Biz에서 `sN_post.sh` 실행이 가능한지
* NAMESPACE가 Biz 검증에 전달되었는지

## 실패 문의 시 전달 정보

실패 문의 시 다음을 전달하세요.

* 해당 시점에 수행된 Create / Delete / Post / Pipeline 로그 파일
* 선택한 Namespace
* (필요 시) Domain

> 비밀번호, Cookie, Access Token 등 인증 정보는 전달하지 마세요.

---

# 9. 메뉴 안내

## 9.1 제품 선택 (`run.sh`)

| 메뉴 | 설명 |
| --- | --- |
| `[1]` | CONTRABASS |
| `[2]` | VIOLA |
| `[0]` | 종료하기 |

## 9.2 인증 방식

| 메뉴 | 설명 |
| --- | --- |
| `[1]` | Cookie 기반 인증 (CMP) |
| `[2]` | Bearer Token 인증 (Bootfactory) |
| `[0]` | 제품 선택으로 돌아가기 |

## 9.3 VIOLA 메인 메뉴

| 메뉴 | 설명 |
| --- | --- |
| `[1]`~`[6]`, `[9]`~`[11]` | 시나리오 Create / Delete |
| `[7]`, `[8]`, `[12]` | UI 수동 확인 (스크립트 미제공) |
| `[abn]` | 비정상 dataset TC |
| `[p]` | 통합 파이프라인 (Harbor push · API Post 검증) |
| `[b]` | 시나리오 별 전체 일괄 실행 (create → post → delete) |
| `[100]` | 환경 재선택 (Auth / Bearer) |
| `[101]` | 환경 설정 변경 |
| `[102]` | 로그 조회 |
| `[103]` | 잔여 리소스 전체 삭제 |
| `[0]` | 제품 선택으로 나가기 |

---

# 10. 시나리오 개요

| 번호 | 시나리오 | 주요 검증 대상 |
| --- | --- | --- |
| 1 | 기본 리소스 생성·배포 및 스케줄 백업/복원 | ConfigMap, Secret, RBAC, Quota, PV/PVC, Deployment, Service, 스케줄 백업 |
| 2 | 배치 작업 및 스케줄 | Job, CronJob, DaemonSet, StatefulSet |
| 3 | 네트워크 검증 | Service, Ingress, TLS Secret, NetworkPolicy |
| 4 | HPA 오토스케일링 | HPA, Deployment |
| 5 | VPA 오토스케일링 | VPA, Deployment |
| 6 | 서비스 메시 구성 | Istio DestinationRule, VirtualService, Gateway 등 |
| 7 | 대시보드 | VIOLA UI 수동 확인 |
| 8 | 추가 클러스터 | 준비 중 (3.0.4+) |
| 9 | Helm MariaDB 배포/업그레이드/롤백 | Service Catalog, Helm |
| 10 | GPU Pod 부하 | GPU Pod (post 없음) |
| 11 | CSI MariaDB 배포/업그레이드/롤백 | StatefulSet, StorageClass, 업그레이드/롤백 |
| 12 | Grafana | VIOLA UI 수동 확인 (3.0.5+) |
| abn | 비정상 dataset | 의도적 실패 케이스 (`templates/s_abn/`) |

---

# 11. 전체 실행 순서

## 11.1 개별 시나리오 권장 흐름

```text
[p] Harbor push
→ 시나리오 Create
→ [p] API Post 검증
→ 시나리오 Delete
→ [103] 잔여 확인
```

## 11.2 일괄 실행 `[b]`

```text
[b] 시나리오 별 전체 일괄 실행
```

고객사 요구사항을 선택하면 일괄 대상 시나리오가 결정됩니다.

| 선택 | 포함 시나리오 |
| --- | --- |
| 기본 | S01 ~ S06 |
| Helm | + S09 |
| GPU | + S10 |
| StorageClass | + S11 |

일괄 대상에서 제외되는 항목:

* S07, S08, S12 (UI 수동·준비 중)
* 개별 수행이 필요한 경우

실행 흐름:

```text
요구사항 선택
→ Biz SSH 확인
→ 시나리오마다 create → post → delete
→ manifest 요약 (config/ids/batch/manifest.tsv)
```

S09 / S10 / S11은 일괄 시작 전 preflight 확인이 있을 수 있습니다.

## 권장 전체 흐름

```text
환경·인증 설정
→ [p] Harbor push
→ [b] 일괄 실행 또는 개별 Create/Post/Delete
→ [103] 잔여 리소스 확인
→ [102] 로그 확인
```

---

# 12. 로그 확인

로그는 레포 루트의 다음 경로에 저장됩니다.

```text
logs/viola/
```

`products/viola/` 내부가 아니라 레포 루트의 `logs/` 디렉터리입니다.

| 구분 | 기본 경로 |
| --- | --- |
| 생성 로그 | `logs/viola/create/` |
| 삭제 로그 | `logs/viola/delete/` |
| 파이프라인 (Docker/Helm Push · Biz post) | `logs/viola/pipeline/` |
| 토큰 데몬 | `logs/token_viola.log` |

경로가 `env.sh`에서 바뀌었을 수 있으므로, 실제 값은 `config/env.sh`의 `LOG_*_DIR`를 확인하세요.

메인 메뉴에서 다음으로 로그를 조회할 수 있습니다.

```text
[102] 로그 조회
```

### 로그 보관 권장 항목

* 생성 / 삭제 로그
* Post·파이프라인 로그
* 일괄 실행 manifest
* 실패한 시나리오의 오류 구간

---

# 13. 테스트 종료 체크리스트

테스트 종료 전 아래 항목을 확인하세요.

* [ ] 선택 시나리오의 Create / Post / Delete 결과를 확인했다.
* [ ] FAIL 및 SKIP 항목을 확인했다.
* [ ] 삭제 또는 `[103]` 잔여 리소스 정리를 완료했다.
* [ ] Namespace에 자동화 잔여 리소스가 없는지 확인했다.
* [ ] 필요한 로그를 보관했다.
* [ ] 인증 정보가 로그 또는 문서에 포함되지 않았는지 확인했다.

---

# 14. 프로젝트 구조

```text
products/viola/
├── main.sh
├── config/
│   ├── env.sh.template
│   └── images/
│       ├── docker/
│       └── helm/
├── scripts/
│   ├── common/
│   │   ├── menu.sh
│   │   ├── vl_env_flow.sh
│   │   ├── env_setup.sh
│   │   ├── scenario_common.sh
│   │   ├── pipeline/
│   │   ├── batch/
│   │   └── logging/
│   ├── scenarios/
│   │   ├── create/
│   │   └── delete/
│   └── biz-cluster-script/
│       ├── harbor-image-push/
│       └── biz-validate/
└── templates/
```

### 주요 경로

| 경로 | 설명 |
| --- | --- |
| `main.sh` | VIOLA 내부 진입점 (`run.sh`가 호출) |
| `config/env.sh.template` | 환경 설정 template |
| `config/env.sh` | 실제 환경 설정값 |
| `config/images/` | Harbor push용 Docker/Helm 아티팩트 |
| `scripts/common/menu.sh` | 메인 메뉴 |
| `scripts/common/pipeline/` | 통합 파이프라인 |
| `scripts/common/batch/` | 일괄 실행 |
| `scripts/scenarios/` | 시나리오 Create / Delete |
| `scripts/biz-cluster-script/` | Biz Harbor push · post 검증 |
| `templates/` | 시나리오별 API 요청 JSON |

레포 공용 라이브러리:

```text
lib/
```

* `ui.sh`
* `env_check.sh`
* `logger.sh`
* `token.sh`

---

# 15. 코드 수정 시 참고

이 섹션은 자동화 스크립트를 수정하거나 신규 테스트를 추가하는 담당자를 위한 내용입니다.

| 작업 | 주요 수정 위치 |
| --- | --- |
| 시나리오 Create / Delete 단계 | `scripts/scenarios/create/`, `scripts/scenarios/delete/`, `templates/` |
| 메뉴 연결 | `scripts/common/menu.sh` |
| 환경 변수 추가 | `config/env.sh.template`, `scripts/common/env_setup.sh` |
| Auth / Bearer 흐름 | `scripts/common/vl_env_flow.sh` |
| Post 검증 추가 | `scripts/biz-cluster-script/biz-validate/`, `pipeline/` |
| Harbor push 대상 변경 | `config/images/`, `harbor-image-push/` |
| 일괄 실행 범위 | `scripts/common/batch/` |

단계별 공통 기능은 `scripts/common/`을 우선 확인하세요.

주요 공통 범위:

* HTTP 요청 및 인증 헤더
* 토큰 갱신 (Bearer)
* 시나리오 시작·종료·실패 수집
* 로그 포맷 (PASS / FAIL)
* 파이프라인·일괄 실행 연동
* 리소스 ID 저장

---

# 라이선스 및 보안

본 자동화는 내부 테스트 도구로 제공됩니다.

외부 배포 전 다음 항목을 검토해야 합니다.

* 라이선스
* 인증 정보 노출 여부
* 내부 Domain 및 URL 노출 여부
* 테스트 계정 정보
* 로그에 포함된 Namespace 및 리소스 정보
