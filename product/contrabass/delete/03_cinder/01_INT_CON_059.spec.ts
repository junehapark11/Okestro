import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteVolumeImageResources } from './01_INT_CON_059';

const TC_TITLE = 'INT-CON-059 | Cinder 볼륨 이미지 기반 생성 자원 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteVolumeImageResources(page, testInfo);
  });
});
