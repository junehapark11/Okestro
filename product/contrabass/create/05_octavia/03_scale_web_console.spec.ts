import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { openScaleInstanceWebConsole } from './03_scale_web_console';

const TC_TITLE = 'scale 인스턴스 웹콘솔 접속';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(10 * 60_000);
  await runStep(TC_TITLE, async () => {
    await openScaleInstanceWebConsole(page, testInfo);
  });
});
