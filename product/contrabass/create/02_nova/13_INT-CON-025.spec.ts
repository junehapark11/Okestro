import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyDashboardCpuResourceChange } from './13_INT-CON-025';

const TC_TITLE = 'INT-CON-025 | 대시보드 CPU 자원 변동 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(20 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyDashboardCpuResourceChange(page, context, testInfo);
  });
});
