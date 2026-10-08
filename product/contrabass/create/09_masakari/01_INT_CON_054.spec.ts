import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureMasakariScreens } from './01_INT_CON_054';

const TC_TITLE = 'INT-CON-054 | HA 설정 및 HA 호스트 화면 확인';
const TEST_TIMEOUT_MS = 10 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureMasakariScreens(page, testInfo);
  });
});
