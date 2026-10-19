import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyMultiInstanceMigration } from './14_INT-CON-045';

const TC_TITLE = 'INT-CON-045 | 호스트 간 다중 인스턴스 마이그레이션 및 이력 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(40 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyMultiInstanceMigration(page, testInfo);
  });
});
