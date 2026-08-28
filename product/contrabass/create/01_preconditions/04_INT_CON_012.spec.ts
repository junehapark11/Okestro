import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { importPublicKey } from './04_INT_CON_012';

test('INT_CON_012: 공개 키 불러오기 및 키페어 등록 검증', async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep('INT_CON_012 | 공개 키 불러오기 및 키페어 등록 검증', async () => {
    await importPublicKey(page, testInfo);
  });
});
