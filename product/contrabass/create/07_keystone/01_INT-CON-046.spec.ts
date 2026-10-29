import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyProjectInstanceQuota } from './01_INT-CON-046';

const TC_TITLE = 'INT-CON-046 | [3.0.6] 프로젝트 인스턴스 쿼터(Quota) 임계치 제한 및 확장 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(20 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyProjectInstanceQuota(page, testInfo);
  });
});
