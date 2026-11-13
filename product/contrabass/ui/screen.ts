import { expect, type BrowserContext, type Locator, type Page, type Response } from '@playwright/test';
import { warn } from '../../../common/logging/contrabass-run-log';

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

async function readContrabassProjectHeader(page: Page): Promise<string | undefined> {
  const nameSub = page.locator('.btn-navigator .name-sub').first();
  if (await nameSub.isVisible().catch(() => false)) {
    return (await nameSub.innerText()).trim();
  }
  const navigator = page.locator('.btn-navigator').first();
  if (!await navigator.isVisible().catch(() => false)) return undefined;
  const paragraphs = (await navigator.locator('p').allInnerTexts())
    .map(text => text.trim())
    .filter(Boolean);
  return paragraphs.find(text => !/^CONTRABASS$/i.test(text));
}

function projectHeaderMatches(expectedProject: string, actual: string): boolean {
  if (actual.toLocaleLowerCase() === expectedProject.toLocaleLowerCase()) return true;
  return /전체\s*프로젝트|all\s*projects?/i.test(actual);
}

/** CONTRABASS 연결 확인 오버레이가 끝나고 현재 프로젝트 헤더가 안정화될 때까지 기다린다. */
export async function waitForContrabassReady(
  page: Page,
  expectedProject?: string,
): Promise<void> {
  const connectionCheck = page.getByText(/접속 정보를 확인하고 있습니다\.\s*잠시만 기다려 주세요/).first();

  await expect.poll(async () => {
    if (await connectionCheck.isVisible().catch(() => false)) return false;
    const actual = await readContrabassProjectHeader(page);
    if (!actual) return false;
    if (!expectedProject) return true;
    return projectHeaderMatches(expectedProject, actual);
  }, {
    timeout: 120_000,
    intervals: [250, 500, 1_000, 2_000],
  }).toBe(true);
}

const cloudViewHandlers = new WeakMap<Page, Locator>();
const cloudViewDismissInFlight = new WeakSet<Page>();

const CLOUDVIEW_AUTO_POPUP_STORAGE_KEY = 'cloudview_alert_auto_popup';

/** 패널 내부 제목만 본다. 헤더 `Cloud view` 버튼 텍스트와 구분한다. */
function cloudViewPanelHeading(page: Page): Locator {
  return cloudViewPanelRoot(page)
    .getByRole('heading', { name: /^Cloud View$|^CloudeView$/i })
    .or(cloudViewPanelRoot(page).getByText(/^Cloud View$|^CloudeView$/i))
    .first();
}

function cloudViewPanelRoot(page: Page): Locator {
  return page.locator('.cloudview-wrap').filter({ visible: true }).last();
}

function cloudViewPanelWithSettings(page: Page): Locator {
  return page.locator('div').filter({
    has: cloudViewPanelHeading(page),
  }).filter({
    has: page.getByRole('menuitem', { name: '자동 팝업 설정' }),
  }).last();
}

function cloudViewPanelSimple(page: Page): Locator {
  return page.locator('div').filter({
    has: cloudViewPanelHeading(page),
  }).filter({
    has: page.getByRole('button', { name: 'close', exact: true }),
  }).last();
}

async function resolveCloudViewPanel(page: Page): Promise<Locator> {
  const root = cloudViewPanelRoot(page);
  if (await root.isVisible().catch(() => false)) {
    return root;
  }
  const withSettings = cloudViewPanelWithSettings(page);
  if (await withSettings.isVisible().catch(() => false)) {
    return withSettings;
  }
  return cloudViewPanelSimple(page);
}

function cloudViewAutoPopupSwitch(panel: Locator): Locator {
  return panel.locator('li.auto-popup [role="switch"]')
    .or(panel.getByRole('menuitem', { name: '자동 팝업 설정' }).getByRole('switch'))
    .first();
}

function cloudViewCloseButton(panel: Locator): Locator {
  return panel.locator('.cloudview-btns-close button').first()
    .or(panel.getByRole('button', { name: /^close$/i }).first());
}

/**
 * 앱(cloudViewAlertCenterStore)은 페이지를 불러올 때 이 localStorage 값을 한 번만 읽어 자동 팝업 여부를 정한다(없으면 켜짐).
 * 불러온 뒤에 바꾸면 반영되지 않아, 실시간 알림이 오면 패널이 다시 열렸다(2026-11-13 INT-CON-005).
 * 페이지 스크립트보다 먼저 꺼 두려고 문서를 열 때마다 실행되는 init script로 넣는다.
 */
export async function presetCloudViewAutoPopupOff(context: BrowserContext): Promise<void> {
  await context.addInitScript((storageKey) => {
    try {
      localStorage.setItem(storageKey, 'false');
    } catch {
      // about:blank처럼 저장소를 쓸 수 없는 문서는 건너뛴다.
    }
  }, CLOUDVIEW_AUTO_POPUP_STORAGE_KEY);
}

async function persistCloudViewAutoPopupOff(page: Page): Promise<void> {
  await page.evaluate((storageKey) => {
    localStorage.setItem(storageKey, 'false');
  }, CLOUDVIEW_AUTO_POPUP_STORAGE_KEY).catch(() => undefined);
}

async function turnOffCloudViewAutoPopupSwitch(panel: Locator): Promise<void> {
  const autoPopup = cloudViewAutoPopupSwitch(panel);
  if (!await autoPopup.isVisible().catch(() => false)) return;
  if (!await autoPopup.isChecked().catch(() => false)) return;
  // locator handler가 감시하는 switch에는 Playwright click을 쓰지 않는다.
  await autoPopup.evaluate((element: HTMLElement) => {
    element.click();
  });
  await expect.poll(async () => !await autoPopup.isChecked().catch(() => true), {
    timeout: 3_000,
    intervals: [100, 250, 500],
  }).toBe(true).catch(() => undefined);
}

async function domClick(locator: Locator): Promise<void> {
  await locator.evaluate((element: HTMLElement) => {
    element.click();
  });
}

async function isCloudViewPanelOpen(page: Page): Promise<boolean> {
  return cloudViewPanelRoot(page).isVisible().catch(() => false);
}

async function waitForCloudViewPanelClosed(page: Page, timeout = 8_000): Promise<void> {
  await expect.poll(async () => !await isCloudViewPanelOpen(page), {
    timeout,
    intervals: [100, 250, 500, 1_000],
  }).toBe(true);
}

async function toggleCloudViewFromHeader(page: Page): Promise<void> {
  const opener = page.locator('button.btn-cloudview').first()
    .or(page.getByRole('button', { name: /Cloud\s*view|CloudeView/i }).first());
  if (!await opener.isVisible().catch(() => false)) return;
  await domClick(opener);
}

/** 자동 팝업을 끄고 Cloud View 패널을 닫는다. */
async function dismissCloudView(page: Page): Promise<void> {
  if (!await isCloudViewPanelOpen(page)) return;

  await persistCloudViewAutoPopupOff(page);
  const panel = await resolveCloudViewPanel(page);
  await turnOffCloudViewAutoPopupSwitch(panel);

  const closeButton = cloudViewCloseButton(panel);
  if (await closeButton.isVisible().catch(() => false)) {
    await domClick(closeButton);
    // 닫히는 애니메이션 중에 상단 버튼을 누르면 패널이 다시 열려 8초씩 기다리게 된다(2026-11-10 영상 확인).
    // 닫기 버튼 결과를 먼저 기다리고, 그래도 열려 있을 때만 상단 버튼으로 닫는다.
    if (await waitForCloudViewPanelClosed(page, 2_000).then(() => true, () => false)) return;
  }
  if (await isCloudViewPanelOpen(page)) {
    await toggleCloudViewFromHeader(page);
  }
  await waitForCloudViewPanelClosed(page).catch(() => undefined);
}

/** action 동안만 Cloud View 자동 닫기를 끈다. 끝나면(실패해도) 다시 켠다. */
export async function withCloudViewHandlerSuspended<T>(
  page: Page,
  action: () => Promise<T>,
): Promise<T> {
  const openPanel = cloudViewHandlers.get(page);
  if (openPanel) await page.removeLocatorHandler(openPanel);
  try {
    return await action();
  } finally {
    if (openPanel) {
      await page.addLocatorHandler(openPanel, () => handleCloudViewAutoPopup(page));
    }
  }
}

/** 305tst 등 Cloud View(CloudeView) 패널이 목록·행 작업을 가리면 닫는다. */
export async function dismissVisibleCloudViewPanel(page: Page): Promise<void> {
  for (let attempt = 0; attempt < 3; attempt += 1) {
    if (!await isCloudViewPanelOpen(page)) return;
    await withCloudViewHandlerSuspended(page, async () => {
      await dismissCloudView(page);
    });
  }
}

async function handleCloudViewAutoPopup(page: Page): Promise<void> {
  if (cloudViewDismissInFlight.has(page)) return;
  cloudViewDismissInFlight.add(page);
  try {
    // 핸들러 안에서는 자기 자신을 해제·재등록하지 않는다(withCloudViewHandlerSuspended 금지).
    // 해제하면 Playwright가 멈춰 둔 동작에 완료 신호를 보내지 못해 그 동작이 타임아웃까지 멈춘다(2026-11-13 INT-CON-005).
    // 핸들러가 도는 동안에는 Playwright가 핸들러를 다시 부르지 않아 해제할 필요도 없다.
    await dismissCloudView(page);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    warn(`Cloud View 패널을 닫지 못했습니다: ${message.split('\n')[0]}`);
  } finally {
    cloudViewDismissInFlight.delete(page);
  }
}

/**
 * Cloud View 드로어(.cloudview-wrap)가 클릭을 가리면 닫는다.
 * 자동 팝업 ON/OFF와 무관하게 열려 있으면 처리한다.
 */
export async function installCloudViewDismissHandler(page: Page): Promise<void> {
  if (cloudViewHandlers.has(page)) return;
  const openPanel = cloudViewPanelRoot(page);
  await page.addLocatorHandler(openPanel, () => handleCloudViewAutoPopup(page));
  cloudViewHandlers.set(page, openPanel);
}

/** 로그인 직후 자동 팝업을 끄고 패널을 닫아 이후 클릭이 패널에 막히지 않게 한다. */
export async function disableCloudViewAutoPopup(page: Page): Promise<void> {
  const openPanel = cloudViewHandlers.get(page);
  if (openPanel) await page.removeLocatorHandler(openPanel);
  try {
    await persistCloudViewAutoPopupOff(page);
    if (!await isCloudViewPanelOpen(page)) {
      const opener = page.getByRole('button', { name: /Cloud\s*view|CloudeView/i })
        .or(page.locator('button.btn-cloudview'))
        .first();
      if (!await opener.isVisible().catch(() => false)) {
        await dismissVisibleCloudViewPanel(page);
        return;
      }
      await opener.click({ timeout: 5_000 });
      await cloudViewPanelRoot(page).waitFor({ state: 'visible', timeout: 5_000 }).catch(() => undefined);
    }
    if (await isCloudViewPanelOpen(page)) {
      await dismissCloudView(page);
    }
    await dismissVisibleCloudViewPanel(page);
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
