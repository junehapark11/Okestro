import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceTypes } from './05_INT-CON-005';

const TC_TITLE = 'INT-CON-005 | 인스턴스 유형 3종 생성 및 저장';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createInstanceTypes(page, testInfo);
  });
});
