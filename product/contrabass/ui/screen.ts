import { expect, type Locator, type Page, type Response } from '@playwright/test';
import { warn } from '../../../common/log/contrabass-run-log';

export function isSuccessfulReturnCode(value: unknown): boolean {
  if (value === undefined) return true;

  const normalized = typeof value === 'string' && value.trim() !== ''
    ? Number(value)
    : value;

  return typeof normalized === 'number'
    && Number.isInteger(normalized)
    && (normalized === 0 || (normalized >= 200 && normalized < 300));
}

export class ContrabassResponseError extends Error {
  constructor(message: string, readonly status: number, readonly returnCode?: string) {
    super(message);
    this.name = 'ContrabassResponseError';
  }
}

export async function assertContrabassResponse(
  response: Response,
  label: string,
): Promise<Record<string, unknown>> {
  if (!response.ok()) {
    throw new ContrabassResponseError(
      `${label} 요청이 실패했습니다. HTTP ${response.status()}: ${(await response.text()).slice(0, 500)}`,
      response.status(),
    );
  }
  const contentType = response.headers()['content-type'] || '';
  if (!contentType.includes('application/json')) return {};
  let payload: Record<string, unknown>;
  try {
    payload = await response.json() as Record<string, unknown>;
  } catch (error) {
    // 화면 전환과 동시에 Chromium이 응답 본문을 폐기하는 경우가 있다. 이 경우에는
    // 이미 확인한 HTTP 2xx와 뒤이은 화면 반영 검증으로 성공 여부를 확정한다.
    if (error instanceof Error && error.message.includes('Network.getResponseBody')) return {};
    throw error;
  }
  const returnCode = payload.returnCode;
  if (!isSuccessfulReturnCode(returnCode)) {
    throw new ContrabassResponseError(`${label} returnCode가 실패입니다: ${JSON.stringify(payload)}`,
      response.status(), String(returnCode));
  }
  return payload;
}

/** CONTRABASS 연결 확인 오버레이가 끝나고 현재 프로젝트 헤더가 안정화될 때까지 기다린다. */
export async function waitForContrabassReady(
  page: Page,
  expectedProject?: string,
): Promise<void> {
  const current = page.locator('.btn-navigator .name-sub').first();
  const connectionCheck = page.getByText(/접속 정보를 확인하고 있습니다\.\s*잠시만 기다려 주세요/).first();

  await expect.poll(async () => {
    const [headerVisible, overlayVisible] = await Promise.all([
      current.isVisible().catch(() => false),
      connectionCheck.isVisible().catch(() => false),
    ]);
    if (!headerVisible || overlayVisible) return false;
    if (!expectedProject) return true;
    return (await current.innerText()).trim() === expectedProject;
  }, {
    timeout: 120_000,
    intervals: [250, 500, 1_000, 2_000],
  }).toBe(true);
}

const cloudViewHandlers = new WeakMap<Page, Locator>();

function cloudViewPanel(page: Page): Locator {
  return page.locator('div').filter({
    has: page.getByRole('heading', { name: 'Cloud View', exact: true }),
  }).filter({
    has: page.getByRole('menuitem', { name: '자동 팝업 설정' }),
  }).last();
}

function checkedAutoPopupSwitch(page: Page): Locator {
  return cloudViewPanel(page)
    .getByRole('menuitem', { name: '자동 팝업 설정' })
    .getByRole('switch', { checked: true });
}

/** 자동 팝업을 끄고 Cloud View 제목 옆 닫기 버튼으로 패널을 닫는다. */
async function dismissCloudView(page: Page): Promise<void> {
  const panel = cloudViewPanel(page);
  const autoPopup = panel.getByRole('menuitem', { name: '자동 팝업 설정' }).getByRole('switch');
  if (await autoPopup.isChecked().catch(() => false)) {
    // 핸들러가 감시하는 스위치를 다시 클릭하면 서로 기다린다. DOM click으로 끈다.
    await autoPopup.evaluate((element: HTMLElement) => {
      element.click();
    });
  }
  const closeButton = panel.getByRole('button', { name: 'close', exact: true }).first();
  if (await closeButton.isVisible().catch(() => false)) {
    await closeButton.click({ force: true, timeout: 3_000 });
  }
}

async function handleCloudViewAutoPopup(page: Page): Promise<void> {
  try {
    await dismissCloudView(page);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    warn(`Cloud View 패널을 닫지 못했습니다: ${message.split('\n')[0]}`);
  }
}

/**
 * 자동 팝업이 켜진 Cloud View가 보이면 스위치를 끄고 패널을 닫는다.
 * 스위치가 꺼지면 뒤쪽 패널 때문에 다음 클릭을 기다리지 않는다.
 */
export async function installCloudViewDismissHandler(page: Page): Promise<void> {
  if (cloudViewHandlers.has(page)) return;
  const openPanel = checkedAutoPopupSwitch(page);
  await page.addLocatorHandler(openPanel, () => handleCloudViewAutoPopup(page));
  cloudViewHandlers.set(page, openPanel);
}

/** 로그인 직후 자동 팝업을 끄고 패널을 닫아 이후 클릭이 패널에 막히지 않게 한다. */
export async function disableCloudViewAutoPopup(page: Page): Promise<void> {
  const openPanel = cloudViewHandlers.get(page);
  if (openPanel) await page.removeLocatorHandler(openPanel);
  try {
    const heading = page.getByRole('heading', { name: 'Cloud View', exact: true });
    if (!await heading.isVisible().catch(() => false)) {
      const opener = page.getByRole('button', { name: /Cloud\s*view/i })
        .or(page.locator('button.btn-cloudview'))
        .first();
      if (!await opener.isVisible().catch(() => false)) return;
      await opener.click({ timeout: 5_000 });
      await heading.waitFor({ state: 'visible', timeout: 5_000 }).catch(() => undefined);
    }
    if (await heading.isVisible().catch(() => false)) {
      await dismissCloudView(page);
    }
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    warn(`Cloud View 자동 팝업을 끄지 못했습니다: ${message.split('\n')[0]}`);
  } finally {
    if (openPanel) {
      await page.addLocatorHandler(openPanel, () => handleCloudViewAutoPopup(page));
    }
  }
}

/** 목록 데이터 로딩 오버레이가 사라질 때까지 기다린다. */
export async function waitForContrabassListReady(page: Page): Promise<void> {
  await expect.poll(async () => page.locator('.ant-spin-blur').count(), {
    timeout: 60_000,
    intervals: [250, 500, 1_000],
  }).toBe(0);
}
