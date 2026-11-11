import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyThresholdAutoscalingLoadBalancer } from './02_INT-CON-036';

const TC_TITLE = 'INT-CON-036 | 로드밸런서 임계치 기반 오토스케일링(Scale-in/out) 동작 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyThresholdAutoscalingLoadBalancer(page, testInfo);
  });
});
