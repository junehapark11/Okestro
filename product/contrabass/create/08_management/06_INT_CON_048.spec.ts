import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyHostMaintenanceMode } from './06_INT_CON_048';

const TC_TITLE = 'INT-CON-048 | 호스트 유지보수 모드 진입 및 인스턴스 마이그레이션 확인';
const TEST_TIMEOUT_MS = 40 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await verifyHostMaintenanceMode(page, testInfo);
  });
});
