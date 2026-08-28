import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createDhcpStaticNetworks } from './07_INT_CON_006';

test('INT_CON_006: DHCP/STATIC 네트워크와 서브넷 생성', async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep('INT_CON_006 | DHCP/STATIC 세그먼트와 서브넷 생성', async () => {
    await createDhcpStaticNetworks(page, testInfo);
  });
});
