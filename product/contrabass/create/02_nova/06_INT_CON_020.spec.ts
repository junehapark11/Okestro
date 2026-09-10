import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { resizeNovaInstance } from './06_INT_CON_020';

const TC_TITLE = 'INT_CON_020 | 인스턴스 사양 변경 및 적용 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(12 * 60_000);
  await runStep(TC_TITLE, async () => {
    await resizeNovaInstance(page, testInfo);
  });
});
