import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceSnapshot } from './08_INT-CON-023';
import { assertDhcpInstanceUsable } from './dhcp-dependency';

const TC_TITLE = 'INT-CON-023 | 인스턴스 스냅샷 생성 및 스냅샷 인스턴스 복원 검증';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    assertDhcpInstanceUsable();
    await createInstanceSnapshot(page, context, testInfo);
  });
});
