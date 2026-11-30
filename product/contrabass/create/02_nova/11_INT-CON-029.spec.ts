import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyInstancePowerControls } from './11_INT-CON-029';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-029 | 인스턴스 종료·시작·Soft/Hard Reboot 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await verifyInstancePowerControls(page, testInfo);
  });
});
