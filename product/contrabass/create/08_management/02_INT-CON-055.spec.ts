import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { captureInfrastructureDiagrams } from './02_INT-CON-055';

const TC_TITLE = 'INT-CON-055 | 인프라 구성도 조회';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureInfrastructureDiagrams(page, testInfo);
  });
});
