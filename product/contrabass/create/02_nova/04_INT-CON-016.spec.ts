import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyQemuGuestAgent } from './04_INT-CON-016';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-016 | 웹 콘솔 QEMU Guest Agent 상태 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await verifyQemuGuestAgent(page, context, testInfo);
  });
});
