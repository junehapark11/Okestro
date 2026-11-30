import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { attachNovaInterface } from './07_INT-CON-022';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-022 | 인스턴스 보조 네트워크 인터페이스 연결 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await attachNovaInterface(page, testInfo);
  });
});
