import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteExtendedVolumeResources } from './07_INT-CON-017';

const TC_TITLE = 'INT-CON-017 | Cinder 확장 부팅 볼륨 및 인스턴스 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteExtendedVolumeResources(page, testInfo);
  });
});
