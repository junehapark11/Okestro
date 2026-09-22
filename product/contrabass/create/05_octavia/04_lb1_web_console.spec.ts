import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { openLb1InstanceWebConsole } from './04_lb1_web_console';

const TC_TITLE = 'lb1 인스턴스 웹콘솔 접속';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(10 * 60_000);
  await runStep(TC_TITLE, async () => {
    await openLb1InstanceWebConsole(page, testInfo);
  });
});
