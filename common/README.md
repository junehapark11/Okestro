[fixtures.ts]
1. test - 콘솔 진입 후 스펙 경로의 제품으로 전환하고, 끝나면 영상을 저장하는 공용 test
2. startPath - 시나리오 시작 경로 (기본값 `/`)
3. expect - Playwright expect 재수출

[global-setup.ts]
1. AUTH_STATE_PATH - 인증 상태 저장 경로 (`.playwright/auth/user.json`)
2. globalSetup - 테스트 전 로그인 후 인증 상태를 저장

[utils/actions.ts]
1. UI_TIMEOUT - UI 대기 시간 (30초)
2. productFromTestFile - 스펙 경로에서 제품명 추출 (`product/viola/...` → viola)
3. isOnProduct - 현재 URL이 해당 제품 경로인지 확인
4. selectLanguage - 로그인 화면 언어 변경
5. ensureProduct - 헤더에서 제품 화면으로 전환
6. findMenuItem - 메뉴 텍스트로 클릭할 요소 찾기
7. openMenuGroup - 접힌 상위 메뉴 펼치기
8. waitForMainText - 본문에 텍스트가 보일 때까지 대기
9. clickMenuItem - 사이드바 메뉴 클릭 후 본문 제목 대기
10. clickTab - 본문 상단 탭 클릭
11. searchByKeyword - 목록 검색창 입력 후 조회
12. reloadPage - 페이지 새로고침
13. globToRegExp - `*` 와일드카드를 정규식으로 변환
14. clickTableName - 테이블에서 이름과 맞는 행 버튼 클릭
15. runStep - 단계 실행 (실패해도 다음 단계 계속, 결과는 실패로 남김)
16. captureStep - 단계별 스크린샷 촬영

[utils/screenshot.ts]
1. reportArtifactPath - 산출물 저장 경로 생성 (`report/<제품>/<시나리오>/`)
2. screenshotOutputPath - 스크린샷 PNG 경로 생성
3. saveScenarioVideo - 시나리오 영상을 `video.webm`으로 저장
4. takeScreenshot - 현재 페이지를 PNG로 저장

[report/paths.ts]
1. scenarioReportDir - 스펙 경로에서 시나리오 리포트 디렉터리 생성 (`report/<제품>/<시나리오>/`)
2. stepsXlsxPath - 단계 결과 엑셀 경로 (`{시나리오}-YYMMDDhhmmss.xlsx`)

[report/write-steps-xlsx.ts]
1. writeStepsXlsx - test.step 행을 xlsx로 저장

[report/save-scenario-steps.ts]
1. recordScenarioStep - 시나리오 단계 결과 기록
2. saveScenarioStepsXlsx - 시나리오 종료 시 단계 결과를 xlsx로 저장

[utils/ui.mjs]
1. color - ANSI 색상 코드
2. line - 구분선 문자열
3. printHeader - CLI 헤더 출력
4. printSelectMenu - 번호 선택 메뉴 출력
5. printEnvPromptGuide - 환경변수 입력 안내 출력
6. printEnvPromptItem - 환경변수 항목(키, 현재값) 출력
7. envPromptQuestion - 새 값 입력 프롬프트 문자열 생성
