import {
  expect,
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  ensureViolaCluster,
  getClusterName,
  reloadPage,
} from '../viola-common/utils';

import {
  step,
} from '../../../common/logging/viola-step-log';

import {
  captureStep,
  runStep,
  UI_TIMEOUT,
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
        await step(1, 2, '대시보드 화면 이동', async () => {
          await openCatalogScreen(page, 'Dashboard');
          await selectDashboardClusterOrScroll( page, '멀티클러스터 대시보드',);
        });
        await step(2, 2, '대시보드 메트릭 확인', async () => {
          await reloadPage(page);

          const clusterName = getClusterName();
          const row = page
            .locator('tbody.ant-table-tbody tr.ant-table-row')
            .filter({
              has: page.getByText(clusterName, {
                exact: true,
              }),
            })
            .first();
          const checkbox = row.locator(
            'td.ant-table-selection-column label.ant-checkbox-wrapper',
          );

          await expect(
            row,
            `전체 클러스터 개요에서 "${clusterName}" 행이 없습니다`,
          ).toBeVisible({
            timeout: UI_TIMEOUT,
          });
          await checkbox.scrollIntoViewIfNeeded();

          if (!(await checkbox.locator('input[type="checkbox"]').isChecked())) {
            await checkbox.click();
          }

          await expect(
            checkbox.locator('input[type="checkbox"]'),
            `클러스터 "${clusterName}"가 선택되지 않았습니다`,
          ).toBeChecked({
            timeout: UI_TIMEOUT,
          });
          await expect(
            page.getByText('선택된 클러스터가 없습니다.'),
          ).toBeHidden({
            timeout: UI_TIMEOUT,
          });

          console.log('\n  >> 대시보드 메트릭 확인을 위한 20초 대기...');
          await page.waitForTimeout(20_000);  //그래프 로딩을 위한 20초 대기
          await captureStep( page, testInfo, '90-dashboard-check',   );
        });
      },
    );

  },
);
