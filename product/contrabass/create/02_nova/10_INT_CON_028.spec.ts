import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyInstanceMigration } from './10_INT_CON_028';

const TC_TITLE = 'INT_CON_028 | NOGPU 인스턴스 Live/Cold 마이그레이션 검증';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyInstanceMigration(page, context, testInfo);
  });
});
