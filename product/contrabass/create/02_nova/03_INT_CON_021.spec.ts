import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyNonstopInstance } from './03_INT_CON_021';

const TC_TITLE = 'INT_CON_021 | 무중단 인스턴스 생성 및 사양 변경 검증';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyNonstopInstance(page, context, testInfo);
  });
});
