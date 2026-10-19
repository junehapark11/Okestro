import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { deleteThresholdAlarmResources } from './01_INT-CON-062';

const TC_TITLE = 'INT-CON-062 | 임계치 알람 테스트 자원 삭제';
const TEST_TIMEOUT_MS = 15 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteThresholdAlarmResources(page, testInfo);
  });
});
