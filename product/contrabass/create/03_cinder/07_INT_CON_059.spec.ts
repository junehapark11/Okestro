import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceFromVolumeImage } from './07_INT_CON_059';

const TC_TITLE = 'INT-CON-059 | Cinder 볼륨 이미지 기반 인스턴스 생성 검증';
const TEST_TIMEOUT_MS = 45 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createInstanceFromVolumeImage(page, testInfo);
  });
});
