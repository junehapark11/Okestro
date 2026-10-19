import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { runStaticAndDhcpQosConsole } from './02_INT-CON-034';

const TC_TITLE = 'INT_CON_034 | 네트워크 QoS';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(20 * 60_000);
  await runStep(TC_TITLE, async () => {
    await runStaticAndDhcpQosConsole(page, context, testInfo);
  });
});
