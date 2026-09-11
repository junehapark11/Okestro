import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteSnapshotVolumeResources } from './02_INT_CON_058';

const TC_TITLE = 'INT-CON-058 | Cinder 볼륨 스냅샷 기반 생성 자원 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteSnapshotVolumeResources(page, testInfo);
  });
});
