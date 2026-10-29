import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyDashboardGrafanaLink } from './02_INT-CON-003';

const TC_TITLE = 'INT-CON-003 | 대시보드 그라파나 연동 확인';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await verifyDashboardGrafanaLink(page, context, testInfo);
  });
});
