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
  openInstanceListByMenu,
  openInstanceWebConsole,
  switchProject,
} from '../../utils';

const CTRL_C_PRESSES = 3;

async function focusConsole(consolePage: Page): Promise<void> {
  await consolePage.bringToFront();
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  await expect(canvas).toBeVisible({ timeout: 30_000 });
  await canvas.click({ position: { x: 40, y: 40 }, force: true });
}

async function interruptToShellPrompt(consolePage: Page): Promise<void> {
  await focusConsole(consolePage);
  for (let attempt = 1; attempt <= CTRL_C_PRESSES; attempt += 1) {
    await consolePage.keyboard.press('Control+C');
    await consolePage.waitForTimeout(2_000);
  }
  await consolePage.waitForTimeout(3_000);
}

async function openLoggedInConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
): Promise<Page> {
  await page.bringToFront();
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  return openInstanceWebConsole(page, context, instanceName, row, false);
}

async function typeConsoleLine(consolePage: Page, value: string): Promise<void> {
  await focusConsole(consolePage);
  await consolePage.keyboard.type(value, { delay: 100 });
  await consolePage.keyboard.press('Enter');
}

export async function runStaticAndDhcpQosConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const dhcpName = getIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const staticName = getIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  const staticIp = getIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP);
  if (!dhcpName || !staticName || !staticIp) {
    throw new Error(
      'DHCP VM, STATIC VM, STATIC IP가 모두 있어야 합니다. INT_CON_014와 INT_CON_015를 먼저 성공시키세요.',
    );
  }

  await switchProject(page, TEST_ENV.projectName);
  await openInstanceListByMenu(page);
  for (const instanceName of [staticName, dhcpName]) {
    await expect(
      await findTableRow(page, instanceName),
      `${instanceName} ACTIVE`,
    ).toContainText(/ACTIVE|활성/i);
  }

  const staticConsole = await openLoggedInConsole(page, context, staticName);
  try {
    await interruptToShellPrompt(staticConsole);
    await typeConsoleLine(staticConsole, './main.sh');
    await staticConsole.waitForTimeout(1_000);
    await typeConsoleLine(staticConsole, '6');
    await typeConsoleLine(staticConsole, '1');
    await staticConsole.waitForTimeout(3_000);

    const dhcpConsole = await openLoggedInConsole(page, context, dhcpName);
    try {
      await interruptToShellPrompt(dhcpConsole);
      await typeConsoleLine(dhcpConsole, './main.sh');
      await dhcpConsole.waitForTimeout(1_000);
      await typeConsoleLine(dhcpConsole, '6');
      await typeConsoleLine(dhcpConsole, '2');
      await typeConsoleLine(dhcpConsole, staticIp);
      await dhcpConsole.waitForTimeout(3_000);
      await captureStep(dhcpConsole, testInfo, 'INT-034-dhcp-qos');
    } finally {
      await dhcpConsole.close().catch(() => undefined);
    }

    await page.bringToFront();
    await focusConsole(staticConsole);
    await staticConsole.waitForTimeout(30_000);
    await captureStep(staticConsole, testInfo, 'INT-034-static-qos');
  } finally {
    await staticConsole.close().catch(() => undefined);
  }
}
