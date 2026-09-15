import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { inspectSystemStatus } from './01_INT_CON_053';

const TC_TITLE = 'INT_CON_053 | 운영 환경 시스템 상태 점검 및 결과 상세 확인';
const TEST_TIMEOUT_MS = 15 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await inspectSystemStatus(page, testInfo);
  });
});
