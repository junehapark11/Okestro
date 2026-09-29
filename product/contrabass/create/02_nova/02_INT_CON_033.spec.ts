import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { runDhcpAndStaticWebConsoles } from './02_INT_CON_033';

const TC_TITLE = 'INT_CON_033 | DHCP·STATIC 인스턴스 웹콘솔 접속';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await runDhcpAndStaticWebConsoles(page, context, testInfo);
  });
});
