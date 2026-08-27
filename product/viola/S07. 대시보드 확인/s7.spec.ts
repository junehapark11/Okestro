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
  'Viola S7. 대시보드 확인',
  async ({ page }, testInfo) => {
    test.setTimeout(60_000); 

    await runStep(
      'INT-VLA-090 | 대시보드 확인',
      async () => {
        await openMenuGroup(
          page,
          '대시보드',
        );
        await selectDashboardClusterOrScroll(
          page,
          '멀티클러스터 대시보드',
        );

        await page.waitForTimeout(10_000);
        await captureStep(
          page,
          testInfo,
          '90-dashboard-check',
        );
      },
    );

  },
);
