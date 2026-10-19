import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { TEST_ENV } from '../../support/env';
import { ensureProjectQuotaUnlimited } from './01_INT-CON-001';

const TC_TITLE = 'INT-CON-001 | 프로젝트 재활용 또는 생성 후 쿼터 무제한 설정';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(300_000);
  await runStep(TC_TITLE, async () => {
    await ensureProjectQuotaUnlimited(page, TEST_ENV.projectName, testInfo);
  });
});
