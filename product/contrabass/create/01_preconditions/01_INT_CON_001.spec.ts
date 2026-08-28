import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { TEST_ENV } from '../../support/env';
import { ensureProjectQuotaUnlimited } from './01_INT_CON_001';

test.use({ allowStartScreenReset: true });

test('INT_CON_001: 프로젝트 재활용 또는 생성 후 쿼터 무제한 설정', async ({ page }, testInfo) => {
  test.setTimeout(300_000);
  await runStep('INT_CON_001 | 프로젝트 재활용 또는 생성 후 쿼터 무제한 설정', async () => {
    await ensureProjectQuotaUnlimited(page, TEST_ENV.projectName, testInfo);
  });
});
