import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureControllerHostBackup } from './08_INT_CON_061';

const TC_TITLE = 'INT-CON-061 | 컨트롤러 호스트 DB 백업 및 백업 스케줄 확인';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureControllerHostBackup(page, testInfo);
  });
});
