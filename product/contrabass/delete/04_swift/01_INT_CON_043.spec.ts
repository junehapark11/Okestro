import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteSwiftVolumeBackupResources } from './01_INT_CON_043';

const TC_TITLE = 'INT-CON-043 | 추가 볼륨·백업 스케줄 삭제';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteSwiftVolumeBackupResources(page, testInfo);
  });
});
