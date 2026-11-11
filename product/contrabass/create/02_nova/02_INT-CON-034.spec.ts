import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { runStaticAndDhcpQosConsole } from './02_INT-CON-034';

const TC_TITLE = 'INT-CON-034 | 네트워크 QoS 적용 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await runStaticAndDhcpQosConsole(page, context, testInfo);
  });
});
