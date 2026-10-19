import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createDhcpStaticNetworks } from './07_INT-CON-006';

const TC_TITLE = 'INT-CON-006 | DHCP/STATIC 세그먼트와 서브넷 생성';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createDhcpStaticNetworks(page, testInfo);
  });
});
