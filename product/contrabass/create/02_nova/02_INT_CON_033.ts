import {
  expect,
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  TEST_ENV,
} from '../../support/env';
import {
  findTableRow,
  loginGuestConsole,
  openInstanceListByMenu,
  openInstanceWebConsole,
  runGuestConsoleCommands,
  switchProject,
} from '../../utils';

async function openGuestConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
): Promise<Page> {
  await page.bringToFront();
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  const consolePage = await openInstanceWebConsole(page, context, instanceName, row);
  await loginGuestConsole(
    consolePage,
    TEST_ENV.guestUsername as string,
    TEST_ENV.guestPassword as string,
  );
  return consolePage;
}

async function runInstanceConsoleMenu(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  menuKeys: readonly string[],
  screenshotName: string,
): Promise<void> {
  const consolePage = await openGuestConsole(page, context, instanceName);
  try {
    await runGuestConsoleCommands(consolePage, ['./main.sh', ...menuKeys]);
    await captureStep(consolePage, testInfo, screenshotName);
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}

export async function runDhcpAndStaticWebConsoles(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT_CON_033 실행에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const dhcpName = getIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const staticName = getIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  if (!dhcpName || !staticName) {
    throw new Error(
      'DHCP VM과 STATIC VM이 모두 생성된 뒤에만 웹콘솔을 실행합니다. INT_CON_014와 INT_CON_015를 먼저 성공시키세요.',
    );
  }

  await switchProject(page, TEST_ENV.projectName);
  await openInstanceListByMenu(page);
  for (const instanceName of [dhcpName, staticName]) {
    await expect(
      await findTableRow(page, instanceName),
      `${instanceName} ACTIVE`,
    ).toContainText(/ACTIVE|활성/i);
  }

  const staticConsole = await openGuestConsole(page, context, staticName);
  try {
    await runGuestConsoleCommands(staticConsole, ['./main.sh', '9', '2'], 3_000);
    await staticConsole.waitForTimeout(3_000);
    await runInstanceConsoleMenu(
      page,
      context,
      testInfo,
      dhcpName,
      ['9', '1'],
      'INT_CON_033-dhcp-web-console',
    );
    await staticConsole.bringToFront();
    const staticCanvas = staticConsole.locator('canvas, #noVNC_canvas').first();
    if (await staticCanvas.isVisible().catch(() => false)) {
      await staticCanvas.click({ position: { x: 40, y: 40 }, force: true });
    }
    await staticConsole.waitForTimeout(15_000);
    await captureStep(staticConsole, testInfo, 'INT_CON_033-static-receive');
  } finally {
    await staticConsole.close().catch(() => undefined);
  }
}
