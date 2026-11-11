import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createDhcpNovaInstance } from './01_INT-CON-014';

const TC_TITLE = 'INT-CON-014 | DHCP 기반 인스턴스 생성 및 보안 안내 문구 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createDhcpNovaInstance(page, testInfo);
  });
});
