import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteSwiftIncrementalBackupResources } from './02_INT_CON_044';

const TC_TITLE = 'INT-CON-044 | 증분 백업 스케줄·볼륨 삭제';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteSwiftIncrementalBackupResources(page, testInfo);
  });
});
