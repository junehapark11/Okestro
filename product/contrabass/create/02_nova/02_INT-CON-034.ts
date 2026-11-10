import {
  expect,
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  TEST_ENV,
} from '../../support/env';
import { findTableRow } from '../../ui/table';
import { openInstanceListByMenu } from '../../support/nova-instance';
import { loginGuestConsoleIfPrompted, openInstanceWebConsole } from '../../support/console';

const CTRL_C_PRESSES = 3;
const LOGIN_PROMPT_TIMEOUT_MS = 30_000;

/**
 * 콘솔 화면에 키 입력 포커스를 준다.
 * 좌상단 강제 클릭은 noVNC 툴바(Esc 등 특수키 버튼)를 누를 수 있어, 포커스만 주고 안 잡힐 때만 중앙을 클릭한다.
 */
async function focusConsole(consolePage: Page): Promise<void> {
  await consolePage.bringToFront();
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  await expect(canvas).toBeVisible({ timeout: 30_000 });
  await canvas.focus().catch(() => undefined);
  const focused = await canvas.evaluate(element => element === document.activeElement).catch(() => false);
  if (!focused) await canvas.click({ timeout: 3_000 }).catch(() => undefined);
}

async function interruptToShellPrompt(consolePage: Page): Promise<void> {
  await focusConsole(consolePage);
  for (let attempt = 1; attempt <= CTRL_C_PRESSES; attempt += 1) {
    await consolePage.keyboard.press('Control+C');
    await consolePage.waitForTimeout(2_000);
  }
  await consolePage.waitForTimeout(3_000);
}

/**
 * 웹콘솔을 열고 셸 프롬프트까지 준비한다.
 * 실행 중인 명령(main.sh 등)은 Ctrl+C로 멈추고, 화면 글자 인식(OCR)으로 로그인 화면이면 게스트 계정으로 로그인한다.
 * 이미 로그인된 콘솔이면 로그인은 건너뛴다.
 */
async function openLoggedInConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
): Promise<Page> {
  await page.bringToFront();
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  const consolePage = await openInstanceWebConsole(page, context, instanceName, row, false);
  await interruptToShellPrompt(consolePage);
  await focusConsole(consolePage);
  await loginGuestConsoleIfPrompted(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
    waitForPrompts: true,
    promptTimeoutMs: LOGIN_PROMPT_TIMEOUT_MS,
  });
  return consolePage;
}

/**
 * 콘솔 탭을 닫기 전에 iperf3 서버를 Ctrl+C로 멈춘다.
 * 탭만 닫으면 VM 안에서 iperf3 -s가 계속 돌아, 같은 VM을 쓰는 다음 TC(032 등)가 셸 프롬프트를 찾지 못한다.
 * DHCP 쪽 iperf3 클라이언트는 30초 뒤 스스로 끝나므로 멈추지 않는다(멈추면 STATIC 수신이 끊김).
 */
async function stopConsoleCommand(consolePage: Page): Promise<void> {
  await interruptToShellPrompt(consolePage).catch(() => undefined);
  await consolePage.close().catch(() => undefined);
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
      'DHCP VM, STATIC VM, STATIC IP가 모두 있어야 합니다. INT-CON-014와 INT-CON-015를 먼저 성공시키세요.',
    );
  }

  await step(1, 4, '인스턴스 ACTIVE 확인', async () => {
    await openInstanceListByMenu(page);
    for (const instanceName of [staticName, dhcpName]) {
      await expect(
        await findTableRow(page, instanceName),
        `${instanceName} ACTIVE`,
      ).toContainText(/ACTIVE|활성/i);
    }
    detail({ project: TEST_ENV.projectName, dhcp: dhcpName, static: staticName, staticIp });
  });

  const staticConsole = await step(2, 4, 'STATIC 웹콘솔 QoS 수신 대기', async () => {
    const opened = await openLoggedInConsole(page, context, staticName);
    await typeConsoleLine(opened, './main.sh');
    await opened.waitForTimeout(1_000);
    await typeConsoleLine(opened, '6');
    await typeConsoleLine(opened, '1');
    await opened.waitForTimeout(3_000);
    return opened;
  });
  try {
    await step(3, 4, 'DHCP 웹콘솔 QoS 트래픽 전송', async () => {
      const dhcpConsole = await openLoggedInConsole(page, context, dhcpName);
      try {
        await typeConsoleLine(dhcpConsole, './main.sh');
        await dhcpConsole.waitForTimeout(1_000);
        await typeConsoleLine(dhcpConsole, '6');
        await typeConsoleLine(dhcpConsole, '2');
        await typeConsoleLine(dhcpConsole, staticIp);
        await dhcpConsole.waitForTimeout(3_000);
        await captureStep(dhcpConsole, testInfo, 'INT-CON-034-dhcp-qos');
      } finally {
        await dhcpConsole.close().catch(() => undefined);
      }
    });

    await step(4, 4, 'STATIC QoS 수신 확인', async () => {
      await page.bringToFront();
      await focusConsole(staticConsole);
      await staticConsole.waitForTimeout(30_000);
      await captureStep(staticConsole, testInfo, 'INT-CON-034-static-qos');
    });
  } finally {
    await stopConsoleCommand(staticConsole);
  }
}
