========================================================================
 Playwright UI 자동화 - 팀 작업 가이드
========================================================================

 기존 API 테스트로 확인하기 어려운 화면(대시보드, 후처리 확인 등)을 Playwright로 옮기는 것이 목적입니다.

 테스트 한 건(TC)마다 성공/실패를 엑셀(xlsx)에 남기고, 필요한 화면은 스크린샷으로 같이 남깁니다

========================================================================
 1. 처음 세팅
========================================================================

   1) Node.js 가 설치된 상태에서 프로젝트 폴더로 이동
   2) 의존성 설치

        npm install
        npx playwright install chromium

   3) 프로젝트 환경설정(.env 파일)
      - BASE_URL, 로그인 계정, 제품별 값(NAMESPACE 등)을 본인 환경에 맞게 수정
      - 제품별 값은 #viola, #contrabass 같은 주석 아래에 모아 둔다


========================================================================
 2. 실행 방법
========================================================================

        npm test

   순서:
     run.mjs 실행 -> 환경설정(.env 값)
       -> 제품 선택 (viola, contrabass 등)
       -> 시나리오 선택
       -> 해당 spec 파일이 실행됨 -> 시나리오 수행 완료 후, xlsx 파일로 결과 저장

   특정 시나리오만 바로 돌리고 싶을 때 (선택 화면 없이):

        npx playwright test product/viola/s1


========================================================================
 3. 새 시나리오 생성
========================================================================

 [3-1] 파일 위치

   런처가 시나리오를 찾으려면 아래 경로에 *.spec.ts 파일이 있어야 합니다.

        product/{제품이름}/{시나리오이름}/{시나리오이름}.spec.ts

   예)
        product/viola/s3/s3.spec.ts

   이렇게 만들면 npm test 메뉴에 "s3" 가 나타납니다.


 [3-2] 코드 뼈대 (복사해서 시작)

   엑셀에 tc_id, tc_name, 결과가 들어가려면
   아래처럼 runStep('TC번호 | TC이름', ...) 형태를 써야 합니다.

     import { test, expect } from '../../../common/fixtures';
     import {
       captureStep,
       clickMenuItem,
       openMenuGroup,
       runStep,
     } from '../../../common/utils/actions';

     test.use({ ignoreHTTPSErrors: true });

     test('Viola S3', async ({ page }, testInfo) => {
       test.setTimeout(420_000);   // 시나리오 제한 시간(밀리초). 없으면 기본 30초

       await runStep('INT-VLA-030 | 컨테이너 목록 확인', async () => {
         await openMenuGroup(page, '워크플로우');
         await clickMenuItem(page, '컨테이너 관리');

         await captureStep(page, testInfo, '30-container-list');
       });

       await runStep('INT-VLA-031 | 다음 TC', async () => {
         // 다음 화면 동작
       });
     });

   완성된 예시는 product/viola/s1/s1.spec.ts 를 보면 됩니다.

   참고)
     - test, expect 는 @playwright/test 가 아니라 common/fixtures 에서 가져옵니다.
       (로그인 이후 화면 진입, 제품 전환, 종료 시 엑셀/영상 저장이 들어 있습니다.)
     - INT-VLA-030 같은 번호는 기존 TC 목록의 ID를 그대로 씁니다.


========================================================================
 4. 개발 설계 원칙
========================================================================

 [4-1] TC 제목은 "번호 | 이름"

        await runStep('INT-VLA-017 | Auto Healing 확인', async () => { ... });

   - 세로줄(|) 앞이 엑셀의 tc_id, 뒤가 tc_name 입니다.
   - | 가 없으면 tc_id 칸이 비어 있습니다.
   - Playwright 기본 함수 test.step() 은 쓰지 말고 runStep 만 씁니다.
     (엑셀 저장과, 실패해도 다음 TC를 이어가는 처리가 runStep 에 있습니다.)


 [4-2] TC 한 건 = runStep 한 번

   - 앞선 TC가 실패해도 다음 runStep 은 계속 실행됩니다.
   - 여러 TC를 한 runStep 안에 넣으면, 앞이 실패할 때 뒤는 실행되지 않습니다.


 [4-3] 스크립트 구현 시, 이미 있는 함수를 먼저 찾는다

   스펙 파일에 클릭/검색을 매번 새로 짜지 않습니다.

   순서:
     1. 기존에 구현된 함수가 있는 경우, 해당 함수 사용
       > common/README.md 와 product/viola/README.md (또는 해당 제품 README) 확인.
       > 기존에 구현된 함수 사용할때 고도화가 필요한 경우, 해당 함수를 사용하는 다른 시나리오 영향도 확인 필수.
     2. 해당 기능을 수행하는 함수가 없으면 새로 생성.      
          > viola 와 contrabass 둘 다 쓸 동작     ->  common/
          > 그 제품 화면에서만 쓰는 동작           ->  product/{제품}/utils.ts
          > 그 시나리오에서만 쓰는 동작            ->  product/{제품}/{시나리오}/{시나리오}.ts

    cf. 파일 확장자
    .ts         공통/보조 코드. Playwright가 테스트와 함께 불러 씀
    .spec.ts    실제 테스트. Playwright는 이 확장자만 테스트로 실행함
    .mjs        Node 가 바로 실행하는 스크립트 (런처)

   함수를 추가하거나 바꿨으면 해당 폴더 README 에도 한 줄 적어 둡니다.


========================================================================
 5. 실행 후 결과 파일
========================================================================

 시나리오가 끝나면 아래 폴더에 결과 파일, 캡쳐 이미지가 저장됩니다.

        report/{제품이름}/{시나리오이름}/

 예) viola 의 s1 을 돌리면  ->  report/viola/s1/

     파일                            내용
     ------------------------------  --------------------------------------
     {시나리오}-yymmddhhmmss.xlsx    tc_id, tc_name, 결과, 에러
                                     (성공 초록 / 실패 빨강)
     *.png                           captureStep 으로 찍은 화면
     video.webm                      시나리오 전체 영상

 브라우저로 보는 HTML 리포트는 report/product-report/ 에 있습니다.


========================================================================
 6. 폴더와 파일 종류
========================================================================

 [6-1] 폴더

     playwright/
       run.mjs              npm test 하면 실행되는 선택 화면
       .env                 접속 주소, 계정, 제품별 설정
       common/              제품 공통
         fixtures.ts        공용 test (제품 화면 전환, 끝날 때 영상/엑셀 저장)
         global-setup.ts    테스트 시작 전 로그인해서 인증 정보를 저장
         utils/             메뉴 클릭, 검색, 스크린샷 등
         report/            엑셀 파일 경로와 작성
       product/
         viola/             Viola 시나리오와 Viola 전용 함수
           utils.ts
           s1/s1.spec.ts    시나리오 본체
           s1/s1.ts         s1 에서만 쓰는 보조 코드 (예: MinIO)
         contrabass/
         bootfactory/       로그인용. npm test 제품 목록에는 안 나옴
       report/              실행 결과 (엑셀, 캡처, 영상, HTML)

========================================================================
 7. 자주 쓰는 함수
========================================================================

 공통 (common/utils/actions.ts)

   메뉴/화면 이동 : openMenuGroup, clickMenuItem, clickTab, reloadPage
   목록           : searchByKeyword, clickTableName
   결과 남기기    : runStep, captureStep

 Viola 전용 (product/viola/utils.ts)

   - 네임스페이스에 맞는 테이블 행 찾기 / 삭제
   - 파드 상세 화면 이동, 터미널 명령, 로그 다운로드
   - 볼륨(PV/PVC) Bound 상태 확인

 함수 전체 목록은 각 폴더 README 에 있습니다.
   common/README.md
   product/viola/README.md


========================================================================
 8. 시나리오 구현 방향
========================================================================

 이 프로젝트는 #id 나 div > button.foo 같은 고정 CSS 선택자로 화면을 거의 잡지 않습니다.

 Playwright가 권장하는 방식대로, 사용자가 화면에서 보는 것
 (접근성 역할 + 텍스트)으로 요소를 찾고, 그 로직을 common/utils/actions.ts 같은 공통 함수에 모아 둡니다.


 [8-1] 시나리오 파일에는 "무엇을"만 적는다

   s1.spec.ts 에는 #sidebar-menu 같은 셀렉터가 없습니다.
   메뉴 이름, 검색어처럼 사람이 화면에서 보는 값만 넘깁니다.

     await openMenuGroup(page, '워크플로우');
     await clickMenuItem(page, '컨테이너 관리');

   실제 클릭/대기는 openMenuGroup, clickMenuItem 안에서 처리됩니다.


 [8-2] 공통 함수가 요소를 찾는 방법

   1) 역할(role) + 이름

      HTML의 role="button", role="tab", role="menuitem" 과
      화면에 보이는 글자를 같이 씁니다.

        탭          page.getByRole('tab', { name: '로그' })
        버튼        page.getByRole('button', { name: '조회' })
        제품 전환   getByRole('button', { name: /OKESTRO/i })

      id 가 바뀌어도 버튼 이름만 같으면 동작합니다.

   2) 보이는 텍스트 / placeholder

      메뉴는 CSS id가 아니라 메뉴에 적힌 글자로 찾습니다.

        - '컨테이너 관리' 글자를 getByText 로 찾는다
        - 그 글자의 부모 중에 role="menuitem" 이 있으면 그쪽을 클릭한다
          (글자만 클릭하면 메뉴가 안 열리는 경우가 있음)
        - 상위 메뉴는 aria-expanded 로 접힘/펼침을 본다

      검색창은 id 대신 placeholder 문구로 찾습니다.

        getByPlaceholder(/항목 이름 또는 값을 입력해 주세요|검색어 .../)

   3) CSS는 화면 구조가 필요할 때만

      테이블만 Ant Design 클래스에 기대는 편입니다.

        tbody.ant-table-tbody tr.ant-table-row
          + 이름이 맞는 버튼 / 네임스페이스 텍스트

      #pod-row-123 같은 개별 id는 쓰지 않습니다.


 [8-3] 왜 id를 안 쓰나

   콘솔 UI(Ant Design 등)는 보통 안정적인 id 를 주지 않고, 클래스명도 빌드마다 바뀌기 쉽습니다.

   그래서 화면에 보이는 한글/영문, ARIA role, placeholder 를 기준으로 잡습니다. 
   개발자가 #login-btn 을 심어 주지 않아도 QA가 보는 화면과 같은 조건으로 클릭할 수 있습니다.

   주의)
     - 메뉴/버튼 문구가 바뀌면 테스트도 바꿔야 합니다.
     - 같은 글자가 사이드바와 본문에 둘 다 있으면 waitForMainText 처럼 .last() 로 본문 쪽을 고릅니다.
     - 테이블은 Ant 클래스에 묶여 있어서, 테이블 마크업이 크게 바뀌면 그 부분만 CSS를 손봐야 합니다.

   정리하면, 스펙 파일은 업무 시나리오(메뉴명, TC 번호)이고 CSS/XPath 는 공통 유틸에만 숨겨 둔 형태입니다.

