import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createSecurityGroupWithIngress } from './06_INT_CON_013';

test('INT_CON_013: 보안 그룹 및 모든 포트 Ingress 규칙 생성', async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep('INT_CON_013 | 보안 그룹 및 모든 포트 Ingress 규칙 생성', async () => {
    await createSecurityGroupWithIngress(page, testInfo);
  });
});
