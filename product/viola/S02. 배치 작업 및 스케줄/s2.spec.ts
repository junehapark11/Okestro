import {
  test,
} from '../../../common/fixtures';

import {
  captureStep,
  clickMenuItem,
  clickTab,
  clickTableName,
  searchByKeyword,
  openMenuGroup,
  reloadPage,
  runStep,
} from '../../../common/utils/actions';

import {
  deleteTableRowsByNamespace,
  downloadPodLog,
  expectStatusCountMatchesTotal,
  expectTableNameCount,
  expectVolumeBound,
  runPodTerminalCommand,
} from '../viola-common/utils';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S2. 배치 작업 및 스케줄',
  async ({ page }, testInfo) => {
    test.setTimeout(420_000); // 시나리오 수행 시 소요되는 시간 설정

    await runStep(
      'INT-VLA-022 |  Cronjob 스케줄 작성',
      async () => {
        await openMenuGroup(
          page,
          '워크플로우',
        );
        await openMenuGroup(
          page,
          '워크로드',
        );
        await clickMenuItem(
          page,
          '작업 관리',
        );

        await clickTab(
          page,
          'Cron 작업',
        );

        await searchByKeyword(page, '-cronjob');

        await captureStep(
          page,
          testInfo,
          '22-cron-job',
        );
      },
    );

    await runStep(
      'INT-VLA-023 | Cronjob 스케줄링 에 따른 Job 생성 확인',
      async () => {
        await clickTab(
          page,
          '작업',
        );

        await searchByKeyword(page, '-cronjob');

        await expectTableNameCount(
          page,
          'bqa-s2-*-cronjob-*',
          3,
          'SUCCEEDED',
        );

        await captureStep(
          page,
          testInfo,
          '23-job',
        );
      },
    );

    await runStep(
      'INT-VLA-024 | Job 실행 및 Job 프로세스 진행한 pod 확인',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '파드',
        );

        await searchByKeyword(page, '-cronjob');

        await expectTableNameCount(
          page,
          'bqa-s2-*-cronjob-*',
          3,
          'COMPLETED',
        );
        await clickTableName(
          page,
          'bqa-s2-*-cronjob-*',
        );

        await page.waitForTimeout(3_000);

        await captureStep(
          page,
          testInfo,
          '24-cronjob-pod',
        );

        await downloadPodLog(
          page,
          testInfo,
          'nginx',
        );

      },
    );

    await runStep(
      'INT-VLA-025 | job 단독 생성 및 실행 - 정상동작',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        
        await searchByKeyword(page, '-job-success');

        await expectTableNameCount(
          page,
          'bqa-s2-*-job-success-*',
          'COMPLETED',
        );
        await clickTableName(
          page,
          'bqa-s2-*-job-success-*',
        );

        await page.waitForTimeout(3_000);

        await captureStep(
          page,
          testInfo,
          '25-job-success-pod',
        );

        await downloadPodLog(
          page,
          testInfo,
          'nginx',
        );

        await clickMenuItem(
          page,
          '작업 관리',
        );

        await searchByKeyword(page, '-job-success');

        await expectTableNameCount(
          page,
          'bqa-s2-*-job-success',
          1,
          'SUCCEEDED',
        );
        await clickTableName(
          page,
          'bqa-s2-*-job-success',
        );
        await captureStep(
          page,
          testInfo,
          '25-job-success',
        );
      },
    );

    await runStep(
      'INT-VLA-026 | job 단독 생성 및 실행 - 오류 동작',
      async () => {
        await clickMenuItem(
          page,
          '작업 관리',
        );
                
        await searchByKeyword(page, '-job-fail');

        await expectTableNameCount(
          page,
          'bqa-s2-*-job-fail',
          1,
          'FAILED',
        );
        await clickTableName(
          page,
          'bqa-s2-*-job-fail',
        );
        await captureStep(
          page,
          testInfo,
          '26-job-fail',
        );

        await clickMenuItem(
          page,
          '컨테이너 관리',
        );

        await searchByKeyword(page, '-job-fail');

        await expectTableNameCount(
          page,
          'bqa-s2-*-job-fail-*',
          'STARTERROR',
        );
        await clickTableName(
          page,
          'bqa-s2-*-job-fail-*',
        );
        await captureStep(
          page,
          testInfo,
          '26-job-fail-pod',
        );
      },
    );

    await runStep(
      'INT-VLA-027 | DaemonSet 생성 및 수정',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '데몬셋',
        );

        await searchByKeyword(page, '-daemonset');

        await expectTableNameCount(
          page,
          'bqa-s2-*-daemonset',
          1,
          'RUNNING',
        );

        await clickTableName(
          page,
          'bqa-s2-*-daemonset',
        );

        await page.waitForTimeout(3_000);

        await expectStatusCountMatchesTotal(
          page,
        );

        await captureStep(
          page,
          testInfo,
          '27-daemonset',
        );

        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '파드',
        );

        await searchByKeyword(page, '-daemonset');

        await expectTableNameCount(
          page,
          'bqa-s2-*-daemonset-*',
          'RUNNING',
        );
        await clickTableName(
          page,
          'bqa-s2-*-daemonset-*',
        );
        await downloadPodLog(
          page,
          testInfo,
          'nginx',
        );
        await captureStep(
          page,
          testInfo,
          '27-daemonset-pod',
        );
      },
    );

    await runStep(
      'INT-VLA-028 | 스토리지 클래스를 대신할 PV 2개 생성',
      async () => {
        await clickMenuItem(
          page,
          '스토리지',
        );
        await clickMenuItem(
          page,
          '볼륨 관리',
        );

        await expectVolumeBound(
          page,
          'bqa-s2-*',
        );

        await captureStep(
          page,
          testInfo,
          '28-pvc',
        );

        await clickTab(
          page,
          '퍼시스턴트 볼륨',
        );

        await expectVolumeBound(
          page,
          'bqa-s2-*',
        );

        await captureStep(
          page,
          testInfo,
          '28-pv',
        );
      },
    );

    await runStep(
      'INT-VLA-029 | 스테이트풀셋 상세 확인',
      async () => {
        await openMenuGroup(
          page,
          '워크로드',
        );
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '스테이트풀셋',
        );

        await searchByKeyword(page, '-statefulset');

        await clickTableName(
          page,
          'bqa-s2-*-statefulset',
        );

        await expectStatusCountMatchesTotal(
          page,
        );

        await captureStep(
          page,
          testInfo,
          '29-statefulset',
        );

        await clickMenuItem(
          page,
          '컨테이너 관리',
        );

        await clickTab(
          page,
          '파드',
        );

        await searchByKeyword(page, '-statefulset');

        await expectTableNameCount(
          page,
          'bqa-s2-*-statefulset-*',
          'RUNNING',
        );
        await clickTableName(
          page,
          'bqa-s2-*-statefulset-*',
        );
        await runPodTerminalCommand(page, 'cat /usr/share/senario/test.txt','hello')
        await captureStep(
          page,
          testInfo,
          '29-statefulset-pod',
        );

      },
    );

    await runStep(
      'INT-VLA-030 | StatefulSet 데이터 유지 확인',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
  
        await searchByKeyword(page, '-statefulset');

        await deleteTableRowsByNamespace(page, {
          name: 'bqa-s2-*-statefulset-*',
        });  

        await captureStep(
          page,
          testInfo,
          '30-statefulset-delete',
        );

        await page.waitForTimeout(30_000); //재기동까지 30초 대기
        await reloadPage(page);

        await searchByKeyword(page, '-statefulset');
        await clickTableName(
          page,
          'bqa-s2-*-statefulset-*',
        );

        await runPodTerminalCommand(page, 'cat /usr/share/senario/test.txt','hello')
        await captureStep(
          page,
          testInfo,
          '30-statefulset-pod',
        );
      },
    );
  },
);
