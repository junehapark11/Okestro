import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifyRequestedInstanceClone } from './01_INT-CON-024';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-024 | 인스턴스 복제 및 복제본 생성 확인 (Nova 마지막 확인)';

/* 앞선 01_INT-CON-024에서 요청한 복제본({prefix}vm-clone-{시각})이 인스턴스 목록에 있으면 PASS, 없으면 FAIL. */
test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(20 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await verifyRequestedInstanceClone(page, testInfo);
  });
});
