import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createKeypair } from './03_INT_CON_011';

const TC_TITLE = 'INT_CON_011 | 키페어 생성 및 프라이빗 키 다운로드 검증';

test(TC_TITLE, async ({ page, artifactPath }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createKeypair(page, testInfo, artifactPath);
  });
});
