import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyOptimalPlacementHostFilter } from './10_INT-CON-063';

const TC_TITLE = 'INT-CON-063 | [3.0.6] 호스트 그룹 최적 배치 시 가용 호스트(Enable & UP) 자동 필터링 조건 검증';
const TEST_TIMEOUT_MS = 20 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await verifyOptimalPlacementHostFilter(page, testInfo);
  });
});
