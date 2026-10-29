import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyResourceDashboard } from './01_INT-CON-002';

const TC_TITLE = 'INT-CON-002 | 콘트라베이스 자원 사용 대시보드 조회';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await verifyResourceDashboard(page, testInfo);
  });
});
