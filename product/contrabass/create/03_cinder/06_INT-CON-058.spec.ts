import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { restoreVolumeFromSnapshot } from './06_INT-CON-058';

const TC_TITLE = 'INT-CON-058 | Cinder 볼륨 스냅샷 기반 볼륨 복원 검증';
const TEST_TIMEOUT_MS = 40 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await restoreVolumeFromSnapshot(page, testInfo);
  });
});
