import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { createThresholdAlarmAndWatchCloudView } from './05_INT-CON-062';

const TC_TITLE = 'INT-CON-062 | 임계치 알람 생성 후 CloudView 실시간 경보 확인';
const TEST_TIMEOUT_MS = 20 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createThresholdAlarmAndWatchCloudView(page, context, testInfo);
  });
});
