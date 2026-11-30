import { inflateSync } from 'node:zlib';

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
  requireIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { findTableRow } from '../../ui/table';
import { openInstanceListByMenu } from '../../support/nova-instance';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

const LOGIN_PROMPT_TIMEOUT_MS = 30_000;
/** 사전조건 INT-CON-032 정적 경로의 다음 경로(Next hop) 호스트 번호 */
const STATIC_ROUTE_HOST = 20;

function hostInCidr(cidr: string, host: number): string {
  const [address] = cidr.split('/');
  const octets = address.split('.');
  if (octets.length !== 4) throw new Error(`STATIC 서브넷 CIDR이 올바르지 않습니다: ${cidr}`);
  octets[3] = String(host);
  return octets.join('.');
}

function paethPredictor(left: number, up: number, upLeft: number): number {
  const estimate = left + up - upLeft;
  const leftDistance = Math.abs(estimate - left);
  const upDistance = Math.abs(estimate - up);
  const upLeftDistance = Math.abs(estimate - upLeft);
  if (leftDistance <= upDistance && leftDistance <= upLeftDistance) return left;
  if (upDistance <= upLeftDistance) return up;
  return upLeft;
}

function clipHasBrightPixel(png: Buffer): boolean {
  let offset = 8;
  let width = 0;
  let height = 0;
  let bytesPerPixel = 0;
  const chunks: Buffer[] = [];
  while (offset + 8 <= png.length) {
    const length = png.readUInt32BE(offset);
    const type = png.toString('ascii', offset + 4, offset + 8);
    const data = png.subarray(offset + 8, offset + 8 + length);
    if (type === 'IHDR') {
      width = data.readUInt32BE(0);
      height = data.readUInt32BE(4);
      bytesPerPixel = data[9] === 6 ? 4 : data[9] === 2 ? 3 : 0;
    } else if (type === 'IDAT') {
      chunks.push(Buffer.from(data));
    } else if (type === 'IEND') {
      break;
    }
    offset += 12 + length;
  }
  if (width < 1 || height < 1 || bytesPerPixel === 0 || chunks.length === 0) return false;

  const stride = width * bytesPerPixel;
  const raw = inflateSync(Buffer.concat(chunks));
  const pixels = Buffer.alloc(height * stride);
  let source = 0;
  for (let y = 0; y < height; y += 1) {
    const filter = raw[source];
    source += 1;
    const row = y * stride;
    const previous = row - stride;
    for (let index = 0; index < stride; index += 1) {
      const left = index >= bytesPerPixel ? pixels[row + index - bytesPerPixel] : 0;
      const up = y > 0 ? pixels[previous + index] : 0;
      const upLeft = y > 0 && index >= bytesPerPixel ? pixels[previous + index - bytesPerPixel] : 0;
      const value = raw[source + index];
      if (filter === 1) pixels[row + index] = (value + left) & 255;
      else if (filter === 2) pixels[row + index] = (value + up) & 255;
      else if (filter === 3) pixels[row + index] = (value + Math.floor((left + up) / 2)) & 255;
      else if (filter === 4) pixels[row + index] = (value + paethPredictor(left, up, upLeft)) & 255;
      else pixels[row + index] = value;
    }
    source += stride;
  }

  for (let y = 0; y < height; y += 4) {
    for (let x = 0; x < width; x += 4) {
      const pixel = (y * width + x) * bytesPerPixel;
      if (pixels[pixel] + pixels[pixel + 1] + pixels[pixel + 2] > 150) return true;
    }
  }
  return false;
}

/** 로그인 화면은 위쪽 두 줄만 있고 가운데는 비어 있다. 캔버스 픽셀은 읽지 않는다. */
async function isLoginScreen(consolePage: Page): Promise<boolean> {
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  const box = await canvas.boundingBox({ timeout: 3_000 }).catch(() => null);
  const viewport = consolePage.viewportSize();
  if (!box || !viewport || box.width < 10 || box.height < 10) return false;

  const top = {
    x: Math.max(0, Math.floor(box.x)),
    y: Math.max(0, Math.floor(box.y)),
    width: Math.floor(Math.min(box.width, viewport.width - Math.max(0, box.x))),
    height: Math.floor(Math.min(box.height * 0.2, viewport.height - Math.max(0, box.y))),
  };
  const middle = {
    x: top.x,
    y: Math.floor(box.y + box.height * 0.4),
    width: top.width,
    height: Math.floor(Math.min(box.height * 0.25, viewport.height - (box.y + box.height * 0.4))),
  };
  if (top.width < 10 || top.height < 10 || middle.width < 10 || middle.height < 10) return false;

  const topShot = await consolePage.screenshot({ clip: top, animations: 'disabled', timeout: 3_000 });
  const middleShot = await consolePage.screenshot({ clip: middle, animations: 'disabled', timeout: 3_000 });
  return clipHasBrightPixel(topShot) && !clipHasBrightPixel(middleShot);
}

async function waitForLoginPrompt(consolePage: Page): Promise<void> {
  const deadline = Date.now() + LOGIN_PROMPT_TIMEOUT_MS;
  let seen = false;
  while (Date.now() < deadline) {
    const ready = await isLoginScreen(consolePage).catch(() => false);
    if (ready && seen) return;
    seen = ready;
    const remaining = deadline - Date.now();
    if (remaining <= 0) return;
    await consolePage.waitForTimeout(Math.min(1_000, remaining));
  }
}

async function openGuestConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
): Promise<Page> {
  await page.bringToFront();
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  const consolePage = await openInstanceWebConsole(page, context, instanceName, row, false);
  await waitForLoginPrompt(consolePage);
  await loginGuestConsole(
    consolePage,
    TEST_ENV.guestUsername as string,
    TEST_ENV.guestPassword as string,
  );
  return consolePage;
}

async function openStaticConsoleWithoutLogin(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  await page.bringToFront();
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  const consolePage = await openInstanceWebConsole(page, context, instanceName, row, false);
  try {
    await consolePage.bringToFront();
    await captureStep(consolePage, testInfo, 'INT-CON-033-static-console-open');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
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
    throw new Error('INT-CON-033 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const dhcpName = getIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  // 정적 경로의 다음 경로(.20)에 있는 VM. 015가 빈 IP로 만들었으면 .20을 쓰던 이전 회차 VM이다.
  const staticName = getIdsEnv(IDS_KEYS.STATIC_ROUTE_INSTANCE_NAME)
    ?? getIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  if (!dhcpName || !staticName) {
    throw new Error(
      'DHCP VM과 STATIC VM이 모두 생성된 뒤에만 웹콘솔을 실행합니다. INT-CON-014와 INT-CON-015를 먼저 성공시키세요.',
    );
  }

  await step(1, 4, '인스턴스 ACTIVE 확인', async () => {
    await openInstanceListByMenu(page);
    for (const instanceName of [dhcpName, staticName]) {
      await expect(
        await findTableRow(page, instanceName),
        `${instanceName} ACTIVE`,
      ).toContainText(/ACTIVE|활성/i);
    }
    const routeIp = hostInCidr(requireIdsEnv(IDS_KEYS.SUBNET_CIDR), STATIC_ROUTE_HOST);
    await expect(
      await findTableRow(page, staticName),
      `${staticName}의 IP가 정적 경로 다음 경로(${routeIp})여야 합니다`,
    ).toContainText(routeIp);
    detail({ project: TEST_ENV.projectName, dhcp: dhcpName, static: staticName, routeIp });
  });

  const staticConsole = await step(2, 4, 'STATIC 웹콘솔 진입', async () => {
    await openStaticConsoleWithoutLogin(page, context, testInfo, staticName);
    return openGuestConsole(page, context, staticName);
  });
  try {
    await step(3, 4, '정적 경로 패킷 전송', async () => {
      await runGuestConsoleCommands(staticConsole, ['./main.sh', '9', '2'], 3_000);
      await staticConsole.waitForTimeout(3_000);
      await runInstanceConsoleMenu(
        page,
        context,
        testInfo,
        dhcpName,
        ['9', '1'],
        'INT-CON-033-dhcp-web-console',
      );
    });
    await step(4, 4, 'STATIC 패킷 수신 확인', async () => {
      await staticConsole.bringToFront();
      const staticCanvas = staticConsole.locator('canvas, #noVNC_canvas').first();
      if (await staticCanvas.isVisible().catch(() => false)) {
        await staticCanvas.click({ position: { x: 40, y: 40 }, force: true });
      }
      await staticConsole.waitForTimeout(15_000);
      await captureStep(staticConsole, testInfo, 'INT-CON-033-static-receive');
    });
  } finally {
    await staticConsole.close().catch(() => undefined);
  }
}
