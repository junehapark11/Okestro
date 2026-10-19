import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { addPrometheusListenerAndCheckMonitoring } from './05_INT-CON-064';

const TC_TITLE = 'INT-CON-064 | 로드밸런서 Prometheus 리스너 추가 및 모니터링 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await addPrometheusListenerAndCheckMonitoring(page, testInfo);
  });
});
