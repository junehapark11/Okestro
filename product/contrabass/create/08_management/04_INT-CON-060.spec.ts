import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { captureSystemServiceTabs } from './04_INT-CON-060';

const TC_TITLE = 'INT-CON-060 | 시스템 정보 서비스 화면 조회';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureSystemServiceTabs(page, testInfo);
  });
});
