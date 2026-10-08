import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import { ensureViolaCluster } from '../viola-common/utils';

import {
  captureStep,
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
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-090 | 대시보드 확인',
      async () => {
        await openCatalogScreen(page, 'Dashboard');
        await selectDashboardClusterOrScroll( page, '멀티클러스터 대시보드',);

        await page.waitForTimeout(20_000);  //그래프 로딩을 위한 20초 대기
        await captureStep( page, testInfo, '90-dashboard-check',   );
      },
    );

  },
);
