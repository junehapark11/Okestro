import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { runDhcpAndStaticWebConsoles } from './02_INT-CON-033';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-033 | 라우터 정적 경로(Static Route) 설정 및 패킷 전달 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await runDhcpAndStaticWebConsoles(page, context, testInfo);
  });
});
