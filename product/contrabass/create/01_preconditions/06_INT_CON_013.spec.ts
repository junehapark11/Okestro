import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createSecurityGroupWithIngress } from './06_INT_CON_013';

const TC_TITLE = 'INT_CON_013 | 보안 그룹 및 모든 포트 Ingress 규칙 생성';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createSecurityGroupWithIngress(page, testInfo);
  });
});
