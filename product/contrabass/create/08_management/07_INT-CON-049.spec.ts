import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureOptimalPlacement } from './07_INT-CON-049';

const TC_TITLE = 'INT-CON-049 | 호스트 그룹 내 다중 호스트 자원 최적 배치 및 실행 확인 (조회까지)';
const TEST_TIMEOUT_MS = 10 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureOptimalPlacement(page, testInfo);
  });
});
