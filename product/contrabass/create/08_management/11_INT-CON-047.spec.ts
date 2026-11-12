import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyMultiInstanceMigration } from './11_INT-CON-047';

const TC_TITLE = 'INT-CON-047 | 다중 마이그레이션 기능 및 이력 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(40 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyMultiInstanceMigration(page, testInfo);
  });
});
