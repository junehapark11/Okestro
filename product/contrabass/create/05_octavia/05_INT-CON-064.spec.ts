import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { addPrometheusListenerAndCheckMonitoring } from './05_INT-CON-064';

const TC_TITLE = 'INT-CON-064 | [3.0.6] 로드밸런서 상세 모니터링 탭을 통한 실시간 리스너 트래픽 합산 확인';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await addPrometheusListenerAndCheckMonitoring(page, testInfo);
  });
});
