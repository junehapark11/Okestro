import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { openScaleInstanceWebConsole } from './03_scale_web_console';

const TC_TITLE = 'INT-CON-036 | 로드밸런서 임계치 기반 오토스케일링(Scale-in/out) 동작 확인 - scale 인스턴스 부하 발생';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await openScaleInstanceWebConsole(page, testInfo);
  });
});
