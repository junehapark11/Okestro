import { runStep } from '../../../../common/utils/actions';
import { test } from '../../fixtures';
import { inspectRackConfiguration } from './03_INT-CON-056';

const TC_TITLE = 'INT-CON-056 | 데이터센터·랙·장비 구성 정보 조회';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await inspectRackConfiguration(page, testInfo);
  });
});
