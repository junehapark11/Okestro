# Contrabass UI 테스트

Contrabass는 `fixtures.ts`에서 저장된 인증으로 진입하고 프로젝트를 전환합니다. 각 TC는 preconditions와 동일하게 `번호_TC.spec.ts` + `번호_TC.ts`로 나누며, spec은 제품 fixture의 `test`와 `runStep('TC번호 | TC이름', ...)`을 사용합니다. 동작 함수는 검증이 끝난 화면을 `captureStep`으로 저장합니다.

## Cinder 실행

1. `.env`의 접속 정보와 `PROJECT_NAME`을 설정하고 `npm run test:contrabass:preconditions`를 실행합니다.
2. `npm test` → `contrabass` → `이미지 업로드`로 `INT-CON-004`를 실행합니다(수행망 선택 없음). 일반 preconditions 명령은 이미지 업로드를 제외합니다. 업로드한 이미지가 ACTIVE여야 합니다. 업로드만 실행하면 `report/run/contrabass/create/01_preconditions/INT-CON-004.xlsx`만 갱신되고, `01_preconditions-미지정-*.xlsx` 병합본은 만들지 않습니다. 이후 수행망을 지정해 preconditions를 돌리면 병합 리포트(`01_preconditions-{수행망}-{RUN_STAMP}.xlsx`) 맨 앞에 해당 업로드 결과가 포함됩니다.
3. `npm test` → `contrabass` → `생성` → `03_cinder`, 또는 아래 생성 명령을 실행합니다.
4. 삭제는 `03_cinder`를 먼저 실행한 뒤 `01_preconditions`를 실행합니다. Cinder 생성과 삭제를 동시에 실행하지 않습니다.

```bash
npm run test:contrabass:cinder:list
npm run test:contrabass:cinder
npm run test:contrabass:cinder:delete:list
npm run test:contrabass:cinder:delete
```

생성·삭제 명령은 `contrabass-chromium`, `--workers=1`로 파일 번호 순서대로 실행합니다. 공유 자원을 사용하는 TC가 있으므로 병렬 실행하거나 재시도를 켜지 않습니다. 단일 TC는 `npm run test:contrabass:scenario -- product/contrabass/create/03_cinder/03_INT-CON-039.spec.ts`처럼 실행합니다.

## 사전조건 데이터

원본 `playwright-project`의 manifest, 환경별 자원명, 이미지는 가져오지 않습니다. `product/contrabass/ids.env`(git 제외)에서 현재 프로젝트가 생성한 이름을 읽으며 필수 값이 없으면 누락된 키와 함께 실패합니다.

| 자원 | 사전조건 TC | ids.env 키 |
| --- | --- | --- |
| 프로젝트 | INT-CON-001 | `.env`의 `PROJECT_NAME` |
| 볼륨 그룹 | INT-CON-037 | `PW_VOLUME_GROUP_NAME` |
| 업로드한 이미지 | INT-CON-004 | `PW_UPLOADED_IMAGE_NAME` |
| 인스턴스 유형 | INT-CON-005 | `PW_FLAVOR_NAME` |
| DHCP 네트워크 | INT-CON-006 | `PW_DHCP_NETWORK_NAME` |
| 확장 TC의 STATIC 네트워크·서브넷·포트 | INT-CON-006 | `PW_STATIC_NETWORK_NAME`, `PW_STATIC_SUBNET_NAME`, `PW_STATIC_PORT_NAME` |

이미지를 사용하는 Cinder TC는 업로드한 이미지를 필수로 사용합니다. `IMAGE_NAME`이나 `PW_ACTIVE_IMAGE_NAME`으로 대체하지 않습니다. 키페어를 사용하는 SSH 검증은 원본 Cinder 범위에 없어 추가하지 않았습니다.

041·039·017·059는 자원 생성 전에 선택한 프로젝트의 이미지 API 응답에서 업로드 이미지의 존재 여부와 ACTIVE 상태를 확인합니다. `ids.env`에 이름만 남고 실제 이미지가 삭제되었다면 검색 시간 초과 대신 사전조건 오류로 중단합니다. 이 경우 `INT-CON-004`로 이미지를 다시 업로드해 기록을 갱신한 뒤 실행합니다.

## 이관한 TC

| 생성 파일 | 검증 내용 | 의존 관계 |
| --- | --- | --- |
| `01_INT-CON-017` | 부팅 볼륨으로 인스턴스 생성, 사전조건 STATIC 포트·설정 드라이브 사용, 연결 상태에서 용량 확장 | 사전조건 이미지·인스턴스 유형·STATIC 네트워크·서브넷·포트, Cinder 또는 사전조건 볼륨 타입 |
| `02_INT-CON-038` | 인스턴스 2대 생성, Multiattach 볼륨 타입·볼륨 생성 후 다중 연결 및 웹콘솔 검증 | 사전조건 이미지·인스턴스 유형·DHCP 네트워크 |
| `03_INT-CON-039` | 인스턴스 1대에 데이터 볼륨 2개 연결 및 웹콘솔 lsblk 검증 | 사전조건 이미지·인스턴스 유형·DHCP 네트워크, Cinder 또는 사전조건 볼륨 타입 |
| `04_INT-CON-040` | 루트 볼륨 스냅샷으로 인스턴스 복원 및 웹콘솔 데이터 확인 | 039 원본 인스턴스 재사용(또는 개별 실행 시 자체 생성) |
| `05_INT-CON-041` | Cinder 전용 볼륨 타입과 QoS 생성·연결, 개별 실행 시 볼륨 attach 및 fio 검증 | 사전조건 볼륨 그룹·이미지·인스턴스 유형·DHCP 네트워크 |
| `06_INT-CON-058` | 빈 볼륨 스냅샷 및 스냅샷 기반 볼륨 복원 | 사전조건 프로젝트, Cinder 또는 사전조건 볼륨 타입 |
| `07_INT-CON-059` | 이미지 기반 볼륨 → QCOW2 이미지 → 인스턴스 생성 | 사전조건 이미지·인스턴스 유형·DHCP 네트워크, Cinder 또는 사전조건 볼륨 타입 |

원본 TC ID는 그대로 보존합니다. 파일 이름과 보고서 ID는 `INT-CON-...`를 사용합니다. Cinder 전용 볼륨 타입·QoS는 041에서 생성하며, 볼륨 그룹은 `01_preconditions`의 037을 사용합니다.

삭제는 Nova와 같이 `01_DELETE_CINDER.spec.ts` 하나에서 INT-CON-057로 실행합니다. 순서는 생성의 역순입니다: 059 → 058 → 041 → 040 → 039 → 038 → 017. 복원 인스턴스·볼륨, 스냅샷, 원본 자원을 의존 순서대로 정리하고, QoS·Cinder 볼륨 타입은 041 자원을 지운 뒤 분리·삭제합니다. 사전조건 자원은 해당 삭제 시나리오가 정리합니다. Swift 삭제도 `01_DELETE_SWIFT.spec.ts` 하나에서 INT-CON-057로 043 다음 044를 정리합니다.

## 설정·재실행·증적

용량과 IOPS는 원본 TC의 입력값을 따릅니다. 초기 부팅 볼륨은 12GiB, 다중 연결·확장 볼륨은 20GiB, 독립 볼륨은 12GiB, IOPS는 100입니다. 가용성 존은 UI에서 사용 가능한 첫 번째 값을 선택합니다.

preconditions와 동일한 `generateResourceName(type)`을 사용해 `접두사-종류-YYMMDDHHMMSS` 형식으로 이름을 생성합니다(예: `sj-qos-260910132428`, `sj-inst-multi1-260910132428`). 별도 난수나 Cinder 전용 이름 생성기는 사용하지 않습니다. 생성 전에 30자 제한을 확인하며, 접두사를 포함해 초과하면 설정 오류로 중단합니다.

생성이 확인된 이름을 `PW_CINDER_*_NAME` 키에 저장합니다. 저장된 이름이 있으면 덮어쓰지 않고 삭제 시 기존 이름을 그대로 사용합니다. 삭제 실패 시 이름을 유지하고, 삭제에 성공했거나 자원이 존재하지 않는 이름만 제거합니다.

TC별 xlsx·스크린샷·영상은 `report/contrabass/{create|delete}/03_cinder/{TC 파일 이름에서 번호를 제거한 값}/`에 저장합니다. 실패 화면·trace는 제품 fixture와 Playwright 설정을 사용합니다.

## 추가 시나리오

| 생성 파일 | 검증 내용 | 비고 |
| --- | --- | --- |
| `02_nova/15_INT-CON-019` | DHCP VM 웹 콘솔을 열어 게스트 login/셸 프롬프트가 뜨면 성공, 캡처(로그인·명령 실행 안 함) | 자원 생성 없음 |
| `02_nova/13_INT-CON-025` (026 포함) | 한 시나리오에서 025 → 026 실행: 025는 main.sh CPU 부하 후 대시보드 「프로젝트 가상 CPU 할당량」 상승 확인, 026은 같은 부하로 인스턴스 모니터링 탭 CPU 상승 → 소프트 리부트 → 감소 확인(판정·결과서·캡처는 TC별). 부하는 한 번만 건다: 025가 걸었으면 026이 이어받고, 025가 부하 전에 끝났으면 026이 직접 건다. 부하 전에 대시보드 Top 10이 새로고침 1회 후 30초까지 「데이터가 없습니다」면 025 FAIL, 모니터링 「가상 CPU 사용률」 그래프가 그렇다면 026 FAIL(둘 다 부하 없이 1단계에서 판정) | DHCP VM (웹콘솔 계정 root/cloud1234 고정) |
| `07_keystone/01_INT-CON-046` | 쿼터 전용 프로젝트 생성 → 쿼터 조회 → 인스턴스 쿼터 1로 수정 → (상단 프로젝트 전환) 첫 VM 생성 → 두 번째 VM 생성 거절 확인 → 원래 프로젝트 복귀 | 보안 그룹 default, 삭제는 `delete/07_keystone/01_DELETE_KEYSTONE`(INT-CON-057: 쿼터 VM → 전체 프로젝트로 전환 후 프로젝트) |
| `05_octavia/05_INT-CON-064` | 임계치 로드밸런서에 PROMETHEUS 리스너 추가 → 모니터링 수치 확인 | 036의 로드밸런서 사용, 리스너는 057 삭제 시 함께 삭제 |
| `08_management/06_INT-CON-048` | 호스트 유지보수 모드 실행 → 마이그레이션 → 이력 확인 → 유지보수 모드 해제 | 런처에서 유지보수·이동 호스트, 블록 마이그레이션 선택(`PW_MAINT_*`) |
| `08_management/07_INT-CON-049` | 호스트 그룹 최적배치 조회 결과 캡처(실행 안 함) | 런처에서 호스트 그룹 선택(`PW_HOST_GROUP`) |
| `08_management/08_INT-CON-061` | 관리 > 호스트 > 컨트롤러 탭의 DB 백업·호스트 백업 스케줄 캡처 | 조회 전용 |
| `08_management/10_INT-CON-063` | 런처에서 고른 호스트를 이용 상태 변경으로 비활성화 → 그 호스트 그룹 최적 배치 화면 "호스트" 표에서 제외됐는지 확인 → 다시 활성화 | 런처에서 호스트 선택(`PW_DISABLE_HOST`, `PW_DISABLE_HOST_GROUP`). 048의 `openComputeHostList`·`hostUsageState` 재사용 |
| `08_management/09_INT-CON-065` | CONTRABASS 엔진 연결 창에서 잘못된 Mole IP로 연결 확인 → 실패 문구·연결 버튼(활성·주황색) 확인 → 취소 | 저장 안 함, 기존 엔진 변경 없음 |
| `08_management/11_INT-CON-047` | 같은 호스트에 VM 2대 생성 → 다중 마이그레이션 → 마이그레이션 이력 확인 (02_nova에서 이동, 2026-11-12) | 런처 08_management > 마이그레이션 관련 설정(`MIGRATION_TARGET_HOST`, `BLOCK_MIGRATION`, 02_nova와 같은 값). VM은 Management 삭제에서 정리 |
| `09_masakari/01_INT-CON-054` | HA 설정 목록·상세·HA 호스트 캡처 | 런처에서 HA 설정 선택(`PW_MASAKARI_SEGMENT`), 조회 전용 |
| `10_dashboard/01_INT-CON-002` | 상단 프로젝트를 전체 프로젝트로 바꿔 대시보드(공급자) 가상 자원 개요·전체 가상 CPU/Memory 할당량 값이 뜬 뒤 캡처(상단·하단) | 조회 전용, 끝나면 PROJECT_NAME으로 복귀 |
| `10_dashboard/02_INT-CON-003` | 상단 프로젝트를 전체 프로젝트로 바꿔 대시보드 「노드별 가상 자원 개요」 상세 보기 → 새 탭 Grafana Node Resource Monitoring 캡처 | 조회 전용, 끝나면 PROJECT_NAME으로 복귀 |

`08_management`는 호스트에 영향을 주는 시나리오가 있어 생성 전체 실행에서 제외되며, 런처에서 하나씩 골라 실행합니다.

## 공통 구현

- `support/cinder.ts`: 원본 Page Object의 Cinder 화면 동작을 현재 프로젝트의 목록·검색·상태 대기·생성 유틸과 조합합니다. 인스턴스 생성 단계와 볼륨 생성 폼을 재사용합니다. 확장·포트 지정·설정 드라이브 locator는 원본 Page Object 및 locator dictionary를 기준으로 옮겼습니다.
- `support/cinder-data.ts`: 사전조건 조회, 설정 검증, 고유 자원명 생성·기록, 덮어쓰기 방지 및 삭제 의존성 처리를 제공합니다.
- `delete/03_cinder/01_DELETE_CINDER.ts`: 위 자원 기록 처리와 기존 `deleteListResource`를 조합하여 한 시나리오에서 삭제합니다.
- `support/env.ts`: `IDS_KEYS`의 `CINDER_*` 키로 이관한 테스트 자원을 관리합니다.
- `utils.ts` `installCloudViewDismissHandler`: fixture가 등록하며, 클릭·입력·확인 직전에 Cloud View 패널이 화면을 가리면 닫습니다(자동 팝업 설정은 브라우저 localStorage `cloudview_alert_auto_popup`에 저장됨). 닫을 때는 패널 닫기(X)를 누르고 2초 안에 닫히면 끝내며, 안 닫힐 때만 상단 Cloud View 버튼을 누릅니다(애니메이션 중 다시 열림 방지).
- `ui/screen.ts` `withCloudViewHandlerSuspended`: 넘긴 동작이 도는 동안만 위 자동 닫기를 끄고, 끝나면(실패해도) 다시 켭니다. Cloud View 패널 자체를 확인하는 TC용(INT-CON-062).
- `utils.ts` `optionalRow`: 목록에서 이름으로 행을 찾고, 없으면 실패 대신 `undefined`를 반환합니다.
- `utils.ts` `createNovaInstance`의 `hostName`·`availabilityZone` 옵션: 가용성 존을 고른 뒤 지정한 호스트에 인스턴스를 생성합니다.
- `support/nova-instance.ts` `createNovaInstance`의 `projectName`·`securityGroupName` 옵션: 생성 폼에서 고를 프로젝트·보안 그룹을 바꿉니다(없으면 PROJECT_NAME·사전조건 보안 그룹). `securityGroupName: 'default'`면 default 보안 그룹만 체크합니다. `expectFailure`는 쿼터 초과 문구(쿼터/quota)도 실패로 인식합니다(INT-CON-046).
- `support/instance-status-api.ts`의 `waitForInstancesMigratedByApi`는 인스턴스 ID로 목록 API를 조회합니다. `028`은 출발 호스트에서 이동한 VM, `047`은 지정 목적지에 도착한 전체 VM의 ACTIVE·RUNNING을 확인합니다. 중간 오류는 기록하고 계속 대기하며, 시간 초과 시 마지막 상태를 남깁니다.
- `create/05_octavia/octavia-ui.ts` `waitLoadBalancerReady`: 로드밸런서 프로비저닝 상태가 ACTIVE(PENDING 없음)가 될 때까지 기다립니다. `openOctaviaWebConsole`: 공통 `openInstanceWebConsole`로 Octavia 백엔드 VM의 콘솔을 열고, 로그인 후 `main.sh` 메뉴를 입력합니다. `addInstanceNetwork`: 세그먼트 설정 창이 닫히거나 완료되지 않으면 최대 3번 다시 시도하고 로그를 남깁니다.
- `create/04_swift/01_INT-CON-043.ts` `waitForRestoredVolumeAvailable`: 백업 복원 볼륨이 RESTORING 없이 AVAILABLE이 될 때까지 볼륨 목록 행으로 기다립니다(최대 15분, 상태 바뀔 때 로그). 복원 직후 잠깐 available로 보이는 문제 대응, INT-CON-044도 사용.
- `create/08_management/11_INT-CON-047.ts` `hostAvailabilityZone`: 관리 > 호스트 > 컴퓨트 표에서 출발 호스트의 가용성 존을 읽어 호스트 지정 생성에 넘깁니다(환경마다 nova·internal 등 존 이름이 달라 고정값 미사용).
- `create/02_nova/01_INT-CON-024.ts`: DHCP VM 행 작업 "복제" → 고정 IP 추가(DHCP 세그먼트)·보안 그룹(사전조건 SG) → 복제. 개별 실행은 `verifyInstanceCloneNow`로 바로 ACTIVE까지 확인, 전체·Nova 전체는 `requestInstanceClone`(요청만) 후 Nova 마지막 `16_INT-CON-024.spec.ts` `verifyRequestedInstanceClone`에서 목록 확인(없으면 FAIL). 복제본은 이름 설정 창에서 `{prefix}vm-clone-{시각}`으로 바꿔 만들고(기본값 `{원본}_copy`는 원본 이름을 포함해 다른 TC가 행을 잘못 잡음) `CLONE_INSTANCE_NAME`에 저장, Nova 삭제가 VM만 지움.
- `launcher/clone-config.mjs`: 시나리오 선택 > 02_nova > 「복제 관련 설정」에서 024 일관성 보장 스냅샷 허용(`CLONE_CONSISTENT_SNAPSHOT`, 기본 ON)을 고름(이번 실행에만 / .env 저장). 미설정이면 ON으로 실행하고 생성을 막지 않음(`launcher/index.mjs` MODULE_OPTIONAL_SETTINGS).
- `create/03_cinder/05_INT-CON-041.ts`: 전체·개별 실행 모두 4단계(VM·QoS 볼륨 연결 → 웹콘솔 fio)까지 진행하고, 3단계 끝에 `captureQosSpecsSetting`으로 볼륨 타입 > QoS Specs 탭 설정 화면(행에 IOPS가 없으면 QoS Specs 관리 창)을 캡처.
- `create/02_nova/09_INT-CON-027.ts` `createPlacementGroupInstanceSafely`: 배치 그룹 VM 생성 중 세션 만료로 생성 화면이 사라져 실패해도, 인스턴스가 목록에 이미 있으면 생성된 것으로 보고 계속 진행합니다.
- `support/cinder.ts` `configureQosMetadata`: QoS Specs 관리 창이 입력 중 사라지면 다시 열어 최대 3번 입력하고 로그를 남깁니다. 확인 후 저장 요청(`volume-type-qos-meta`) 응답까지 기다린 뒤 목록을 엽니다(INT-CON-041).
- `support/api-response.mts` `listComputeHosts`·`listServersOnHost`·`listHostGroups`·`listMasakariSegments`: 런처 선택지용 호스트·인스턴스·호스트 그룹·HA 설정 목록 API 조회.
- `launcher/api-config.mjs` `withContrabassProject`: 로그인 후 `PROVIDER_NAME`·`PROJECT_NAME` 기준으로 API 조회를 실행합니다.
- `support/console.ts` 콘솔 입력 재시도(`typeVisibleConsoleText`): 입력 글자가 화면에 안 보이면 Alt를 눌렀다 떼고 Ctrl+G를 보낸 뒤 다시 입력합니다(실행 중 Alt+Tab 등으로 VM에 Alt가 눌린 채 남아 `^[p^[i…`로 입력되는 문제 대응). 글자 비교는 OCR 공백·한 글자 오인식(`upt ine`)을 허용합니다.
- `ui/table.ts` `openRowAction`: 행 작업(…) 버튼 후보에서 이름 칸 같은 링크형 버튼(`between-cell-value`, `ant-btn-link`)을 빼고, 재시도 전에 목록 화면을 벗어나 있으면 되돌아온 뒤 다시 엽니다(메뉴가 늦게 떠서 이름을 눌러 상세로 넘어가던 문제, 023·025).
- `support/project.ts` `switchContrabassProject`: 상단 프로젝트 선택(⇄)으로 현재 프로젝트를 바꿉니다(`ALL_PROJECTS`=전체 프로젝트). suitePage를 공유하므로 쓴 TC는 끝에 PROJECT_NAME으로 되돌립니다(003, 046).
- `ocr/eng.traineddata`: 웹콘솔 로그인·명령 결과 확인용 OCR(tesseract.js) 영어 언어 파일(4.0.0_best_int). 저장소에 포함해 폐쇄망·배포본에서도 내려받지 않고 `utils.ts`의 `CONSOLE_OCR_LANG`으로 읽습니다.
- `create/02_nova/nova-ui.ts` `createNovaInstanceSteps`: 인스턴스 생성을 run-log 형식에 맞춰 "생성 폼 입력"과 "ACTIVE 확인" 두 단계로 나눠 실행하고 name·project·flavor·network 등을 기록합니다(동작 순서는 `createNovaInstance`와 같음).
- 테스트 이미지는 .env `IMAGE_NAME` 하나로 관리(`support/env.ts` selectedImageName). 이미지 업로드 후 「업로드한 이미지 사용」을 고르면 런처가 IMAGE_NAME을 업로드 이미지로 바꿈(`launcher/resource-info.mjs`). ids.env `PW_ACTIVE_IMAGE_NAME`은 더 이상 쓰지 않고, 남아 있으면 런처가 시작할 때 IMAGE_NAME으로 옮김. 시나리오 선택 화면에 현재 테스트 이미지 표시.
- 런처 화면의 모듈 이름은 앞 숫자를 빼고 표시(`launcher/config.mjs` contrabassModuleLabel, 02_nova → Nova, 첫 글자 대문자). 폴더 이름·실행 대상은 그대로.
- 잔여 리소스 삭제: 런처 시나리오 선택 > `[c]`(`launcher/resource-cleanup.mjs`). .env 프로젝트에서 이름이 입력값으로 시작하는 자원을 API로 조회해 후보를 보여 주고, 다른 자원이 쓰는 후보는 연결 대상을 표시하고 삭제에서 제외하며, 번호로 직접 제외할 수도 있다(연결된 후보도 함께 남김). Enter 입력 시 의존성 순서로 지운 뒤 다시 조회해 결과를 확인하고 ids.env에서 뺌. 삭제할 인스턴스에 연결된 볼륨(이름 없는 부트 볼륨 포함)과 삭제할 볼륨의 스냅샷·백업·스케줄은 이름이 달라도 후보에 넣고, 남는 볼륨의 것은 제외한다. 인증이 만료되면 다시 로그인한다. ids.env 정리 후 자원 이름 없이 부가 값(`_CIDR`·`_IP`·`_VIP`·`_CREATED`)만 남은 회차는 통째로 지운다. 대상: 임계치 알람·로드밸런서·인스턴스·스냅샷·백업·볼륨·배치 그룹·SSL 인증서·네트워크 자원·볼륨 그룹/타입/QoS·보안 그룹·키페어·Flavor. 이미지와 Swift 컨테이너·프로젝트는 제외.
- 삭제 회차 선택: 모듈 삭제(전체 삭제 제외) 시 `launcher/ids-sections.mjs` `latestDeleteSection`이 ids.env 회차 중 그 모듈이 지우는 키가 있는 가장 최근 회차(제목 날짜 기준)를 자동으로 고른다. 다시 실행하면 그다음 최신 회차가 지워진다. 고른 회차는 `PW_IDS_SECTION`·`PW_IDS_SECTION_KEYS`로 넘기고, `support/env.ts` `getIdsEnv`·`removeIdsEnv`가 그 키들만 고른 회차에서 읽고 지운다(다른 회차 값으로 대체하지 않음). 모듈 키는 delete 폴더 코드의 `IDS_KEYS` 사용처에서 찾고, 사전조건 키는 다른 모듈에서 제외한다. 회차 기록이 없으면 기존 방식(최신 값)으로 실행. 회차는 실행(RUN_STAMP) 단위로 묶여, 실패로 워커가 재시작돼도 같은 실행이면 한 회차에 이어서 기록된다(`saveIdsEnv`·`runSectionTitle`).
- 런처 메뉴: CONTRABASS 메뉴(생성/삭제/관리) 화면을 없애고 바로 시나리오(모듈) 선택 → 생성/삭제 선택 순서로 바꿈. 개별 실행은 [s] → 모듈 → 생성/삭제 → 시나리오. 저장된 리소스 정보 보기 [r]·이미지 업로드 [u]는 시나리오 선택 화면으로 옮김. 시나리오가 없는 모듈(06_barbican 등)도 목록에 나오고, 고르면 "시나리오가 없습니다" 안내 후 돌아감.
- 런처 환경 설정: 「테스트 환경 설정」 메뉴를 없애고 「검증 환경 설정」만 남김. `RESOURCE_PREFIX`는 검증 환경(API 5단계 뒤 6번째 입력)으로 이동. VM 웹콘솔 계정은 `support/env.ts`에서 root/cloud1234 고정. 마이그레이션 설정은 시나리오 선택 > 02_nova 또는 08_management > 「마이그레이션 관련 설정」(같은 값 공유)(`launcher/migration-config.mjs`)에서 고름. 마지막 단계에서 「이번 실행에만 사용」(런처 메모리에만 두고 028·047이 들어간 다음 실행 1회 후 비움) 또는 「.env에 저장해 계속 사용」 선택: 047 이동 호스트(`MIGRATION_TARGET_HOST`), 028·047 공통 블록(`BLOCK_MIGRATION`, 028은 Live에만 적용). 02_nova 생성/삭제 화면과 실행 안내에 현재 값이 표시됨. 2개 중 하나라도 .env에 없으면 02_nova 생성·전체 생성, 08_management의 047 개별 실행을 고를 때 먼저 설정하라는 안내 후 막음(08_management는 MODULE_SETTINGS의 requiredFor로 047만 확인)(삭제·다른 모듈은 그대로). SSL 인증서 경로(`SSL_CERT_PATH`)는 시나리오 선택 > 06_barbican > 「SSL 관련 설정」(`launcher/barbican-config.mjs`)에서 `product/contrabass/certs/` 폴더(하위 폴더 포함, pem·crt·cer·cert·der·key·p12·pfx)의 인증서를 목록에서 고르거나 직접 입력하고(저장소 기준 상대 경로로 저장) 같은 방식(이번 실행에만 / .env 저장)으로 선택. 미설정이면 06_barbican 생성(바비칸 생성 시나리오가 생기면 전체 생성도)을 막음. 모듈별 설정은 `launcher/index.mjs` MODULE_SETTINGS에 등록.
- `create/05_octavia` 035·036·03·04·064, `delete/05_octavia` 057: Nova처럼 run-log 단계(`step`)·상세(`detail`)·자원(`resource`)을 기록합니다(동작 순서는 기존과 같음).
