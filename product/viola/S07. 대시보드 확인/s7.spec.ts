import {
  test,
} from '../../../common/fixtures';

import {
  captureStep,
  openMenuGroup,
  runStep,
} from '../../../common/utils/actions';

import {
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
