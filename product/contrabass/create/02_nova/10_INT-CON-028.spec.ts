import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyInstanceMigration } from './10_INT-CON-028';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-028 | NOGPU 인스턴스 Live/Cold 마이그레이션 검증';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await verifyInstanceMigration(page, context, testInfo);
  });
});
