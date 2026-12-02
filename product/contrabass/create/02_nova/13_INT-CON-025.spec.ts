import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import {
  cleanupDashboardLoad,
  createDashboardLoadSession,
  verifyDashboardCpuResourceChange,
  verifyInstanceMonitoringChange,
} from './13_INT-CON-025';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

// 025에서 건 부하를 026이 이어받도록 한 시나리오에서 TC 두 개를 차례로 실행한다(판정·결과서·캡처는 TC별로 분리).
const TC_025_TITLE = 'INT-CON-025 | 대시보드 CPU 자원 변동 확인';
const TC_026_TITLE = 'INT-CON-026 | 인스턴스 모니터링 정보 조회 및 연동 정합성 검증';
// 런처 개별 실행 목록은 spec의 TC_TITLE 문자열을 그대로 읽으므로 템플릿 문자열이 아닌 일반 문자열로 둔다.
const TC_TITLE = 'INT-CON-025 | 대시보드 CPU 자원 변동 확인 (+ INT-CON-026 모니터링 연동 정합성)';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(30 * 60_000);
  const session = createDashboardLoadSession();
  try {
    await runStep(TC_025_TITLE, async () => {
      assertDhcpInstanceUsable();
      await verifyDashboardCpuResourceChange(page, context, testInfo, session);
    });
    // 025·026은 판정이 독립이다. 부하는 025가 걸었으면 026이 이어받고, 아니면 026이 직접 건다.
    await runStep(TC_026_TITLE, async () => {
      assertDhcpInstanceUsable();
      await verifyInstanceMonitoringChange(page, context, testInfo, session);
    });
  } finally {
    await cleanupDashboardLoad(page, session);
  }
});
