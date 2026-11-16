제품 공통 코드입니다. 로그인, 테스트 실행, 콘솔 로그, 스크린샷·영상, 엑셀 결과를 담당합니다.

[fixtures.ts]
1. test - 콘솔 진입 후 스펙 경로의 제품으로 전환하고, 끝나면 영상과 엑셀을 저장하는 공용 test
2. startPath - 시나리오 시작 경로 (기본값 `/`)
3. expect - Playwright expect 재수출

[login/login.ts]
1. loginWithCredentials - `.env` 계정으로 로그인
2. waitForLoggedInMenu - 로그인 후 메뉴가 보일 때까지 대기

[login/global-setup.ts]
1. AUTH_STATE_PATH - 인증 상태 저장 경로 (`.playwright/auth/user.json`)
2. globalSetup - 테스트 전 로그인 후 인증 상태를 저장

[utils/actions.ts]
1. UI_TIMEOUT - UI 대기 시간 (30초)
2. productFromTestFile - 스펙 경로에서 제품명 추출 (`product/viola/...` → viola)
3. selectLanguage - 로그인 화면 언어 변경
4. ensureProduct - 헤더에서 제품 화면으로 전환
5. findMenuItem - 메뉴 텍스트로 클릭할 요소 찾기
6. openMenuGroup - 접힌 상위 메뉴 펼치기
7. waitForMainText - 본문에 텍스트가 보일 때까지 대기
8. clickMenuItem - 사이드바 메뉴 클릭 후 본문 제목 대기
9. runStep - TC 한 건 실행. 실패해도 다음 TC를 계속하고 결과는 실패로 남김
10. captureStep - 단계별 스크린샷 촬영

[utils/screenshot.ts]
1. reportArtifactPath - 산출물 저장 경로 생성 (`report/run/<제품>/<시나리오>/<실행시각>/`)
2. saveScenarioVideo - 시나리오 영상을 `video.webm`으로 저장
3. queueSharedScenarioVideo - 시나리오가 페이지를 공유할 때 영상 저장을 한 번만 예약
4. flushScenarioVideos - 예약된 영상 저장이 끝날 때까지 대기
5. takeScreenshot - 현재 페이지를 PNG로 저장
6. captureScrolledPage - 긴 화면을 스크롤하며 여러 장으로 저장

[utils/ui.mjs]
1. color - ANSI 색상 코드
2. line - 구분선 문자열
3. LINE_WIDTH - 로그 구분선 너비
4. printHeader - CLI 헤더 출력
5. printSelectMenu - 번호 선택 메뉴 출력
6. printContrabassEnvSetupGuide - Contrabass 환경변수 설정 안내 출력
7. printEnvPromptGuide - 환경변수 입력 안내 출력
8. printEnvPromptItem - 환경변수 항목(키, 현재값) 출력
9. envPromptQuestion - 새 값 입력 프롬프트 문자열 생성

[utils/menu.mjs]
1. select - 번호 선택 메뉴에서 항목, 뒤로 가기, 종료를 받음
2. BACK - 뒤로 가기 선택값
3. QUIT - 종료 선택값

[logging/test-log.ts]
1. init_log - 시나리오 로그 파일을 만들고 콘솔 출력을 파일에도 기록
2. end_log - 로그 세션을 닫음
3. writeSavedArtifact - 저장된 증적, 영상, 로그 파일을 콘솔에 같은 형식으로 출력
4. evidencePath - 산출물 전체 경로를 `실행시각/파일명`으로 줄임
5. useEvidencePath - 산출물 경로를 짧게 만드는 함수를 등록
6. writeScenarioLogLine - 시나리오 로그에 한 줄을 추가
7. violaScenarioFromTestFile - Viola 스펙 경로에서 시나리오 이름 추출
8. contrabassLogContextFromTestFile - Contrabass 스펙 경로에서 로그 폴더와 시나리오 이름 추출

저장 파일 로그 형식:

```text
📎 증적
   screenshot  261021180128/89-service-mesh-check.png

📎 로그
   log         261021160955/24-cronjob-pod.txt

📎 영상
   video       261021180128/video.webm
```

[logging/viola-step-log.ts]
1. step - Viola TC 안의 세부 단계를 실행하고 완료 시각, 순번, 소요 시간을 한 줄로 출력

```text
18:04:19  [STEP 1/2] istiod pod 재시작 ........ ✅ 46.8s
```

[logging/scenario-log.mjs]
1. init_log - 런처용 로그 파일을 만들고 헤더를 기록
2. end_log - 런처 로그 세션을 닫음
3. writeRunPreamble - 실행 대상과 구분선을 기록
4. buildLogFileName - 시나리오 로그 파일 이름 생성
5. buildLogHeader - 실행 OS, 시각, 브라우저, 테스트 수가 포함된 로그 헤더 생성
6. resolveViolaLogContext - Viola 실행 대상의 로그 폴더와 시나리오 이름 결정
7. resolveContrabassLogContext - Contrabass 실행 대상의 로그 폴더와 시나리오 이름 결정

[logging/contrabass-run-log.ts]
1. step - Contrabass TC의 세부 단계를 실행하고 결과 한 줄을 출력
2. detail - 단계 아래에 보조 정보를 출력
3. resource - 생성·삭제된 리소스를 기록
4. testStart - TC 시작을 기록
5. testEnd - TC 종료와 PASS/FAIL/SKIP을 기록
6. openRunSession - Contrabass 실행 로그 세션을 염

[logging/failure-summary-reporter.ts]
1. Viola TC 시작 구분선, 제목, PASS/FAIL과 소요 시간을 콘솔에 출력
2. 실패 원인과 시나리오 요약을 정리

[reporting/paths.ts]
1. scenarioReportDir - 스펙 경로에서 결과 디렉터리 생성 (`report/run/<제품>/<시나리오>/<실행시각>/`)
2. stepsXlsxPath - 단계 결과 엑셀 경로 생성

[reporting/scenario-steps.ts]
1. recordScenarioStep - TC 결과를 메모리에 기록
2. saveScenarioStepsXlsx - 시나리오 종료 시 결과를 xlsx로 저장
3. writeStepsXlsx - 단계 결과 엑셀 저장
4. readStepsXlsx - 단계 결과 엑셀 읽기
5. parseStepTitle - `TC ID | TC 이름` 제목을 분리
6. plannedStepsFromSpec - 스펙 파일의 `runStep` 제목 목록을 읽음

[reporting/product-report/]
1. merge-module.ts - Playwright globalTeardown (contrabass 모듈 통합·개별 후처리)
2. contrabass-individual-postprocess.ts - 개별 TC 후 통합 패치·합성, spec 목록 헬퍼
3. contrabass-image-upload-evidence.ts / .mjs - 004·010 canonical xlsx 행·증적 폴더 (teardown은 .ts, wizard는 .mjs)
5. finalize-viola-report.mjs - Viola 시나리오 run 종료 후 모듈 통합 xlsx

[common/reporting/wizard/]
1. wizard-integration.mjs — 통합 결과서 생성 (엑셀·PPT, 엑셀은 증적 이미지 항상 포함)
2. wizard-pick.mjs — 제품·망·확인 화면
3. wizard-pick-run-select.mjs — merged xlsx 선택·합의
4. wizard-pick-xlsx-ui.mjs — xlsx 목록·매트릭스 출력
5. wizard-cli.mjs — 공통 프롬프트

[env/env-config.mjs]
1. createEnvironmentManager - `.env` 값을 읽고 런처에서 수정

[runner.mjs]
1. createRunner - 선택한 시나리오의 Playwright 테스트를 실행
