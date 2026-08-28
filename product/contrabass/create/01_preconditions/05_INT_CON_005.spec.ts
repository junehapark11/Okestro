import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceTypes } from './05_INT_CON_005';

test('INT_CON_005: 인스턴스 유형 3종 생성 및 저장', async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await runStep('INT_CON_005 | 인스턴스 유형 3종 생성 및 저장', async () => {
    await createInstanceTypes(page, testInfo);
  });
});
