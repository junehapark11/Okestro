import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { importPublicKey } from './04_INT-CON-012';

const TC_TITLE = 'INT-CON-012 | 공개 키 불러오기 및 키페어 등록 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await importPublicKey(page, testInfo);
  });
});
