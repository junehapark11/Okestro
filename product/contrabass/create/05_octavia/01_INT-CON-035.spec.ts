import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyRoundRobinLoadBalancer } from './01_INT-CON-035';

const TC_TITLE = 'INT-CON-035 | 로드밸런서 라운드 로빈(Round Robin) 분산 처리 동작 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifyRoundRobinLoadBalancer(page, testInfo);
  });
});
