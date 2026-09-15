import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createAntiAffinityServerGroup } from './09_INT_CON_027';

const TC_TITLE = 'INT_CON_027 | Anti-Affinity 배치 그룹 생성 및 정책 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(90 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createAntiAffinityServerGroup(page, testInfo);
  });
});
