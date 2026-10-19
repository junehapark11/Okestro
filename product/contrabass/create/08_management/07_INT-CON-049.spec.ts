import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureOptimalPlacement } from './07_INT-CON-049';

const TC_TITLE = 'INT-CON-049 | 호스트 그룹 최적배치 조회';
const TEST_TIMEOUT_MS = 10 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureOptimalPlacement(page, testInfo);
  });
});
