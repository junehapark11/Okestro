import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteRootSnapshotResources } from './04_INT-CON-040';

const TC_TITLE = 'INT-CON-040 | Cinder 루트 볼륨 스냅샷 복원 자원 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteRootSnapshotResources(page, testInfo);
  });
});
