import {
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

export async function verifyQemuGuestAgent(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error('INT-CON-016 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const consolePage = await step(1, 3, '인스턴스 웹콘솔 진입', async () => {
    detail({ instance: instanceName, project: TEST_ENV.projectName });
    return openInstanceWebConsole(page, context, instanceName);
  });

  try {
    await step(2, 3, '게스트 로그인', () => (
      loginGuestConsole(consolePage, guestUsername, guestPassword)
    ));
    await step(3, 3, 'QEMU Guest Agent 상태 확인', async () => {
      await runGuestConsoleCommands(consolePage, [
        'systemctl status qemu-guest-agent --no-pager',
      ]);
      await captureStep(consolePage, testInfo, 'INT-CON-016-success');
    });
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}
