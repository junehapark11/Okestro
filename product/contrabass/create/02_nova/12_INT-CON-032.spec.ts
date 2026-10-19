import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyInterSegmentConnectivity } from './12_INT-CON-032';

const TC_TITLE = 'INT-CON-032 | L3 라우터를 활용한 이기종 세그먼트 간 인스턴스 통신 확인';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyInterSegmentConnectivity(page, context, testInfo);
  });
});
