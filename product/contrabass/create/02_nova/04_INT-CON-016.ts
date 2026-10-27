import {
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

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
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-016 실행에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const consolePage = await openInstanceWebConsole(page, context, instanceName);

  try {
    await loginGuestConsole(
      consolePage,
      TEST_ENV.guestUsername,
      TEST_ENV.guestPassword,
    );
    await runGuestConsoleCommands(consolePage, [
      'systemctl status qemu-guest-agent --no-pager',
    ]);
    await captureStep(consolePage, testInfo, 'INT-CON-016-success');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}
