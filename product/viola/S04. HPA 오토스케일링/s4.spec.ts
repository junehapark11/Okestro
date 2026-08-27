import {
  test,
  expect,
} from '../../../common/fixtures';

import {
  UI_TIMEOUT,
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
  getNamespace,
  openTopPodByNamespace,
  expectStatusCountMatchesTotal,
  expectTableNameCount,
  expectVolumeBound,
  runPodTerminalCommand,
} from '../viola-common/utils';

import {
  clickTableNameWithCpu,
  expectHpaScaleStatusTrue,
  openNotification,
  selectDashboardClusterOrScroll,
} from '../viola-common/s4-s5';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S4. HPA 오토스케일링',
  async ({ page }, testInfo) => {
    test.setTimeout(1_200_000); // 과부하 1분 + scale down 8분 + 나머지 단계 여유 (20분)
    
    await runStep(
      'INT-VLA-045 |  임계치 설정',
      async () => {
        await openMenuGroup(
          page,
          '기본 설정',
        );
        await openMenuGroup(
          page,
          '클러스터 관리',
        );
        await clickMenuItem(
          page,
          '임계치 설정',
        );

        await searchByKeyword(page, '-critical');
        await captureStep(
          page,
          testInfo,
          '45-critical',
        );
      },
    );

    await runStep(
      'INT-VLA-046 | AutoScaling HPA 리소스 생성',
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
          '오토스케일러',
        );

        await searchByKeyword(page, '-autoscale');

        await clickTableName(
          page,
          'bqa-s4-*-autoscale',
        );

        await expectHpaScaleStatusTrue(page);

        await captureStep(
          page,
          testInfo,
          '46-hpa',
        );
      },
    );

    await runStep(
      'INT-VLA-047 | Deployment 대상 생성',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '디플로이먼트',
        );

        await searchByKeyword(page, '-hpa');

        await clickTableName(
          page,
          'bqa-s4-*-hpa-*',
        );

        await page.waitForTimeout(3_000);

        await captureStep(
          page,
          testInfo,
          '47-deployment',
        );

      },
    );

    await runStep(
      'INT-VLA-048 | 검증용 트래픽 과부화 파드 생성 및 테스트',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );

        await clickTab(
          page,
          '파드',
        );
        
        await searchByKeyword(page, '-hpa');

        await clickTableName(
          page,
          'bqa-s4-*-hpa-*',
        );

        await runPodTerminalCommand(page, 'ps -ef',);
        await runPodTerminalCommand(page, 'stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s',);

        await captureStep(
          page,
          testInfo,
          '48-hpa-overload',
        );

        await page.waitForTimeout(100_000);  //stress-ng 1분 40초동안 대기

        await clickMenuItem(
          page,
          '컨테이너 관리',
        );

        await expectTableNameCount(
          page,
          'bqa-s4-*-hpa-*',
          10,
          'RUNNING',
        );

        await searchByKeyword(page, '-hpa');

        await captureStep(
          page,
          testInfo,
          '48-hpa-overload-pod',
        );
      },
    );

    await runStep(
      'INT-VLA-050 | Pod의 상세 탭에서 메트릭 확인',
      async () => {
        await page.waitForTimeout(10_000);
        await reloadPage(page);
        await searchByKeyword(page, '-hpa');

        await clickTableNameWithCpu(
          page,
          'bqa-s4-*-hpa-*',
        );

        await clickTab(page, '메트릭');

        await page.waitForTimeout(5_000);

        await captureStep(
          page,
          testInfo,
          '50-pod-metric',
        );

      },
    );

    await runStep(
      'INT-VLA-051 | 대시보드에서 매트릭 모니터링',
      async () => {
        await openMenuGroup(
          page,
          '대시보드',
        );
        await selectDashboardClusterOrScroll(page);
        await captureStep(
          page,
          testInfo,
          '51-dashboard-metric',
        );
      },
    );

    await runStep(
      'INT-VLA-052 | Namespace의 대시보드에서 매트릭 모니터링',
      async () => {
        await openMenuGroup(
          page,
          '기본 설정',
        );
        await openMenuGroup(
          page,
          '클러스터 관리',
        );
        await clickMenuItem(
          page,
          '네임스페이스 관리',
        );

        await searchByKeyword(page, getNamespace());
        await clickTableName(
          page,
          getNamespace(),
        );

        await captureStep(
          page,
          testInfo,
          '52-namespace-metric',
        );
      },
    );

    await runStep(
      'INT-VLA-053 | 이벤트 모니터링 확인',
      async () => {
        await openMenuGroup(
          page,
          '모니터링',
        );
        await openMenuGroup(
          page,
          '이벤트',
        );
        await searchByKeyword(page, 'bqa-s4');
        await captureStep(
          page,
          testInfo,
          '53-event-monitoring',
        );
      },
    );

    await runStep(
      'INT-VLA-049 | 설정한 임계치 도달 시, 알림 동작 확인',
      async () => {
        await openNotification(page);
        await captureStep(
          page,
          testInfo,
          '49-notification',
        );
      },
    );

    await runStep(
      'INT-VLA-054 | 검증용 파드 제거 및 확인',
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
          '컨테이너 관리',
        );

        console.log('\n ->HPA는 일반적으로 5분 간격으로 scale down을 시도합니다. \n POD 감소 확인을위해 8분 카운트다운 시작합니다...');
        await page.waitForTimeout(480_000); // 8분동안 대기
        await reloadPage(page);

        await searchByKeyword(page, '-hpa');

        await expectTableNameCount(
          page,
          'bqa-s4-*-hpa-*',
          [1, 2],
          'RUNNING',
        );

        await captureStep(
          page,
          testInfo,
          '54-pod-remove',
        );
      },
    );

  },
);
