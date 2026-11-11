import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createManualIpNovaInstance } from './02_INT-CON-015';

const TC_TITLE = 'INT-CON-015 | 수동 IP 할당을 통한 인스턴스 생성 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createManualIpNovaInstance(page, testInfo);
  });
});
