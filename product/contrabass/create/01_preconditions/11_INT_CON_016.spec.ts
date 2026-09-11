import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { addImageQemuMetadata } from './11_INT_CON_016';

const TC_TITLE = 'INT_CON_016 | 이미지 메타데이터 추가 (QEMU 활성화)';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(3 * 60_000);
  await runStep(TC_TITLE, async () => {
    await addImageQemuMetadata(page, testInfo);
  });
});
