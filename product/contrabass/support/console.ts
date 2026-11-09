import {
  expect,
  test,
  type BrowserContext,
  type Locator,
  type Page,
  type Response,
} from '@playwright/test';
import { createHash } from 'node:crypto';
import { accessSync, constants as fileConstants } from 'node:fs';
import { resolve } from 'node:path';
import { createWorker, PSM, type Worker } from 'tesseract.js';
import { CONTRABASS_MENU, openContrabassMenuList } from '../ui/menu';
import { ContrabassResponseError, isSuccessfulReturnCode } from '../ui/screen';
import { findTableRow, openRowAction } from '../ui/table';
import { switchContrabassProject } from './project';
import { withContrabassAuthRetry } from './session-retry';
import { protectGuestConsoleInput } from './console-input';

/** Connect 버튼·캔버스가 그려질 때까지(운영망 noVNC는 30초를 넘기는 경우가 있다). */
const NOVNC_CONNECT_WAIT_MS = 60_000;

function isRemoteConsoleAuthFailure(
  payload: Record<string, unknown>,
): boolean {
  const serialized = JSON.stringify(payload);
  return /TOKEN_EXPIRED|토큰이 만료|returnCode["']?\s*:\s*603/.test(serialized);
}

const REMOTE_CONSOLE_TIMEOUT_MS = 60_000;
const WEB_CONSOLE_ACTION = /웹\s*콘솔|^콘솔$|^Console$/i;
const NOVNC_MARKER = '#noVNC_container, #noVNC_connect_button, canvas.noVNC_canvas, #noVNC_canvas';

function remoteConsoleDialog(page: Page): Locator {
  return page.getByRole('dialog').filter({ hasText: /웹\s*콘솔|web console/i }).last();
}

async function openRemoteConsoleDialog(
  page: Page,
  instanceName: string,
  row: Locator,
  expectedProject?: string,
): Promise<void> {
  await page.keyboard.press('Escape').catch(() => undefined);
  await page.bringToFront();
  try {
    await openRowAction(page, row, WEB_CONSOLE_ACTION, {
      actionLabel: '웹 콘솔',
      maxAttempts: 3,
      refreshListOnRetry: true,
    });
    return;
  } catch (error) {
    if (page.isClosed()) throw error;
    if (await remoteConsoleDialog(page).isVisible()) return;
  }

  await openContrabassMenuList(page, CONTRABASS_MENU.instance, expectedProject);
  const freshRow = await findTableRow(page, instanceName);
  const rowConsole = freshRow.getByRole('button', { name: WEB_CONSOLE_ACTION })
    .or(freshRow.locator('[title*="콘솔"], [aria-label*="콘솔"], [title*="Console"]'))
    .first();
  if (await rowConsole.isVisible()) {
    await rowConsole.click();
    return;
  }

  await freshRow.getByText(instanceName, { exact: true }).first().click();
  const consoleTab = page.getByRole('tab', { name: WEB_CONSOLE_ACTION })
    .or(page.getByRole('link', { name: WEB_CONSOLE_ACTION }))
    .or(page.getByText(/^(?:웹\s*콘솔|콘솔 연결)$/))
    .filter({ visible: true }).first();
  await consoleTab.click({ timeout: 15_000 });
  const dialog = remoteConsoleDialog(page);
  const connect = page.getByRole('button', { name: /^(?:콘솔 연결|웹\s*콘솔|연결|Connect|Console)$/i }).first();
  await connect.or(dialog).filter({ visible: true }).first().waitFor({ timeout: 15_000 });
  if (!await dialog.isVisible()) await connect.click({ timeout: 15_000 });
}

async function findNewRemoteConsoleTab(
  page: Page,
  existingPages: ReadonlySet<Page>,
  consoleUrl: string | undefined,
): Promise<Page | undefined> {
  const matches: Page[] = [];
  for (const candidate of page.context().pages()) {
    if (existingPages.has(candidate) || candidate.isClosed()) continue;
    if (consoleUrl) {
      if (candidate.url() === consoleUrl) matches.push(candidate);
    } else if (await candidate.opener() === page
      && await candidate.locator(NOVNC_MARKER).first().count().catch(() => 0)) {
      matches.push(candidate);
    }
  }
  return matches.length === 1 ? matches[0] : undefined;
}

/** 확인 버튼으로 원격 콘솔을 요청하고, 이번 요청으로 열린 새 탭을 찾는다. */
async function openRemoteConsolePopup(page: Page, instanceName: string): Promise<Page> {
  const namedDialog = remoteConsoleDialog(page);
  const roleDialog = page.getByRole('dialog').last();
  const modal = await namedDialog.isVisible() ? namedDialog
    : await roleDialog.isVisible() ? roleDialog : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });

  const existingPages = new Set(page.context().pages());
  let popup: Page | undefined;
  const onPopup = (candidate: Page) => {
    if (!existingPages.has(candidate)) popup ??= candidate;
  };
  page.on('popup', onPopup);
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && new URL(response.url()).pathname.endsWith('/remote-consoles')
  ), { timeout: REMOTE_CONSOLE_TIMEOUT_MS }).catch(() => undefined);
  const deadline = Date.now() + REMOTE_CONSOLE_TIMEOUT_MS;

  try {
    await modal.getByRole('button', { name: /확인|Confirm/ }).last().click();
    const response: Response | undefined = await responsePromise;
    if (!response) throw new Error(`${instanceName} 원격 콘솔 API가 60초 안에 응답하지 않았습니다.`);
    if (!response.ok()) {
      throw new ContrabassResponseError(
        `${instanceName} 원격 콘솔 API 요청이 실패했습니다. HTTP ${response.status()}`,
        response.status(),
      );
    }
    const payload = await response.json() as Record<string, unknown> & {
      data?: { remoteConsole?: { url?: string } };
    };
    if (!isSuccessfulReturnCode(payload.returnCode)) {
      const status = isRemoteConsoleAuthFailure(payload) ? 401 : 400;
      throw new ContrabassResponseError(
        `${instanceName} 원격 콘솔 API returnCode가 실패입니다: ${JSON.stringify(payload.returnCode)}`,
        status,
        String(payload.returnCode ?? ''),
      );
    }

    const url = payload.data?.remoteConsole?.url;
    const consoleUrl = url && URL.canParse(url, response.url()) ? new URL(url, response.url()).href : undefined;
    while (true) {
      if (popup && !popup.isClosed()
        && (consoleUrl ? popup.url() === consoleUrl : popup.url() !== 'about:blank')) {
        return popup;
      }
      const consolePage = await findNewRemoteConsoleTab(page, existingPages, consoleUrl);
      if (consolePage) return consolePage;
      if (Date.now() >= deadline) break;
      await page.waitForTimeout(300);
    }
    throw new Error(`${instanceName} 원격 콘솔 API는 성공했지만 새 콘솔 창이 60초 안에 열리지 않았습니다.`);
  } catch (error) {
    await popup?.close().catch(() => undefined);
    throw error;
  } finally {
    page.off('popup', onPopup);
  }
}

/** 인스턴스 작업 메뉴에서 웹 콘솔을 열고 noVNC 입력 화면을 준비한다. */
export async function openInstanceWebConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  instanceRow?: Locator,
  waitForGuestPrompt = true,
  expectedProject?: string,
): Promise<Page> {
  void context;
  if (instanceRow) await expect(instanceRow).toContainText(/ACTIVE|활성/i);
  const consolePage = await withContrabassAuthRetry(page, async () => {
    if (expectedProject) await switchContrabassProject(page, expectedProject);
    await openContrabassMenuList(page, CONTRABASS_MENU.instance, expectedProject);
    const row = await findTableRow(page, instanceName);
    await expect(row).toContainText(/ACTIVE|활성/i);
    await openRemoteConsoleDialog(page, instanceName, row, expectedProject);
    return openRemoteConsolePopup(page, instanceName);
  });
  await protectGuestConsoleInput(consolePage);
  await consolePage.waitForLoadState('domcontentloaded');
  await focusGuestConsole(consolePage);

  const advancedByRole = consolePage
    .getByRole('button', { name: /고급|Advanced/ })
    .first();
  const advanced = await advancedByRole.isVisible().catch(() => false)
    ? advancedByRole
    : consolePage.locator('#details-button').first();
  if (await advanced.isVisible().catch(() => false)) {
    await advanced.click();

    const proceedByText = consolePage
      .getByText(/안전하지 않음|Proceed.*unsafe/i)
      .first();
    const proceed = await proceedByText.isVisible().catch(() => false)
      ? proceedByText
      : consolePage.locator('#proceed-link').first();
    await expect(proceed).toBeVisible({ timeout: 10_000 });
    await proceed.click();
    await consolePage.waitForLoadState('domcontentloaded');
    await focusGuestConsole(consolePage);
  }

  await connectNoVncIfNeeded(consolePage);
  await focusGuestConsole(consolePage);
  // 최초 진입 시 noVNC canvas가 게스트 login 프롬프트보다 먼저 표시될 수 있다.
  // 같은 TC에서 이미 로그인한 뒤 재진입할 때는 기다리지 않는다.
  if (waitForGuestPrompt) {
    await waitForGuestPromptReady(consolePage, 180_000);
  }
  await focusGuestConsole(consolePage);
  return consolePage;
}

async function waitForGuestPromptReady(consolePage: Page, timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  let state: 'shell' | 'login' | 'password' | 'unknown' = 'unknown';
  while (Date.now() < deadline) {
    const text = await readGuestConsoleText(consolePage);
    state = guestConsoleState(text);
    if (state === 'login' || state === 'password' || state === 'shell') return;
    if (guestConsoleNeedsShellRecovery(text)) {
      await dismissGuestInteractiveConsole(consolePage, text);
      await consolePage.waitForTimeout(1_500);
      continue;
    }
    await consolePage.waitForTimeout(1_000);
  }
  const lastText = await readGuestConsoleText(consolePage).catch(() => '');
  await attachConsoleEvidence(consolePage, 'guest-console-prompt-missing', lastText);
  throw new Error(
    `게스트 콘솔 프롬프트가 ${Math.round(timeoutMs / 1000)}초 안에 나타나지 않았습니다. 마지막 상태: ${state}`,
  );
}

/**
 * 306은 #noVNC_connect_button을 보여주고, PS는 버튼 없이 캔버스로 바로 들어간다.
 * 캔버스가 버튼 아래에 겹쳐 있을 수 있으므로 버튼을 먼저 확인한다.
 */
async function clickNoVncConnect(connect: Locator): Promise<void> {
  try {
    await connect.click({ timeout: 5_000 });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (!/outside of the viewport/i.test(message)) throw error;
    await connect.evaluate((element: HTMLElement) => element.click());
  }
}

async function connectNoVncIfNeeded(consolePage: Page): Promise<void> {
  const connect = consolePage.locator('#noVNC_connect_button');
  const canvas = consolePage.locator(
    '#noVNC_container canvas, canvas.noVNC_canvas, canvas, #noVNC_canvas',
  ).first();

  const deadline = Date.now() + NOVNC_CONNECT_WAIT_MS;
  while (Date.now() < deadline) {
    if (await connect.isVisible().catch(() => false)) {
      await clickNoVncConnect(connect);
      break;
    }
    if (await canvas.isVisible().catch(() => false)) {
      // 306에서 캔버스보다 연결 버튼이 늦게 그려지는 경우를 한 번 더 본다.
      const lateConnect = await connect
        .waitFor({ state: 'visible', timeout: 2_000 })
        .then(() => true)
        .catch(() => false);
      if (lateConnect) await clickNoVncConnect(connect);
      break;
    }
    await consolePage.waitForTimeout(300);
  }

  await expect(canvas).toBeVisible({ timeout: NOVNC_CONNECT_WAIT_MS });
}

async function focusGuestConsole(consolePage: Page): Promise<void> {
  await consolePage.bringToFront();
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  if (!await canvas.isVisible().catch(() => false)) return;

  // 좌상단 강제 클릭은 noVNC 툴바(Esc 등 특수키 버튼)를 누를 수 있어 포커스만 준다.
  await canvas.focus().catch(() => undefined);
  const focused = await canvas.evaluate(element => element === document.activeElement).catch(() => false);
  if (!focused) {
    // 포커스가 안 잡히면 다른 요소에 가려지지 않은 경우에만 canvas 중앙을 클릭한다.
    await canvas.click({ timeout: 3_000 }).catch(() => undefined);
  }
}

// 저장소의 4.0.0_best_int 영어 모델을 직접 로딩한다.
const CONSOLE_OCR_LANG = resolve(process.cwd(), 'product/contrabass/ocr');
const CONSOLE_OCR_MODEL = resolve(CONSOLE_OCR_LANG, 'eng.traineddata');
const CONSOLE_FAILURE = /login incorrect|no such file|command not found/i;
const CONSOLE_EXPECTATION: Record<string, RegExp> = {
  lsblk: /disk|part/i,
  'cat /mnt/mydata/test.txt': /hello/i,
  'cat /mnt/mydata/mat.txt': /multiattach/i,
};

let consoleOcrWorker: Promise<Worker> | undefined;

function guestConsoleOcr(): Promise<Worker> {
  consoleOcrWorker ??= (async () => {
    let worker: Worker | undefined;
    try {
      accessSync(CONSOLE_OCR_MODEL, fileConstants.R_OK);
      worker = await createWorker('eng', 1, {
        // 다른 PC에 남아 있는 모델을 읽거나 새 캐시를 쓰지 않는다.
        cacheMethod: 'none',
        langPath: CONSOLE_OCR_LANG,
        gzip: false,
      });
      await worker.setParameters({
        tessedit_pageseg_mode: PSM.SINGLE_BLOCK,
        // 콘솔은 고정폭 글꼴이라 단어 사이 공백을 유지해야 "upt ime" 같은 분리가 줄어든다.
        preserve_interword_spaces: '1',
        // 전처리에서 2배 확대하므로 해상도 정보를 고정해 글자 크기 추정 오차를 줄인다.
        user_defined_dpi: '300',
      });
      return worker;
    } catch (cause) {
      await worker?.terminate().catch(() => undefined);
      throw new Error(`[OCR] 프로젝트 모델을 읽거나 초기화하지 못했습니다: ${CONSOLE_OCR_MODEL}`, { cause });
    }
  })();
  return consoleOcrWorker;
}

function consoleLines(text: string): string[] {
  return text.split('\n').map(line => line.trim()).filter(Boolean);
}

function looksLikeLoginPrompt(line: string): boolean {
  return /login\s*:/i.test(line);
}

function looksLikePasswordPrompt(line: string): boolean {
  return /password\s*:/i.test(line);
}

/** noVNC OCR이 @를 e·®로 읽거나 누락하고 커서를 _로 남기는 경우도 확인한다. */
function looksLikeShellPrompt(line: string): boolean {
  if (looksLikeLoginPrompt(line) || looksLikePasswordPrompt(line)) return false;
  if (/[@＠®]/.test(line)) return true;
  // @ 오인식은 계정·호스트·콜론·프롬프트 종결 문자가 모두 있을 때만 허용한다.
  if (/^\s*(?:root|ubuntu|centos|cloud-user|admin)[a-z0-9._-]+\s*:\s*[~\w./'"“”‘’ -]*[#$]\s*_?\s*$/i.test(line)) return true;
  return /^\s*(?:\[[^\]]+\]\s*)?(?:root|ubuntu|centos|cloud-user|admin)?(?::[~\w./-]*)?\s*[#\$]\s*$/i.test(line);
}

function guestConsoleState(text: string): 'shell' | 'login' | 'password' | 'unknown' {
  const lines = consoleLines(text).slice(-3);
  if (lines.some(looksLikePasswordPrompt)) return 'password';
  if (lines.some(looksLikeLoginPrompt)) return 'login';
  if (lines.some(looksLikeShellPrompt)) return 'shell';
  return 'unknown';
}

/** main.sh 메뉴·스크립트 대기 화면은 shell이 아니므로 명령 전에 빠져나와야 한다. */
function guestConsoleNeedsShellRecovery(text: string): boolean {
  const last = consoleLines(text).at(-1) ?? '';
  if (/select\s*:/i.test(text)) return true;
  if (/select\s*:/i.test(last)) return true;
  if (/press enter for menu/i.test(text)) return true;
  if (/golden image test scripts|\bmain\.sh\b/i.test(text)) return true;
  if (/Available interface/i.test(text)) return true;
  if (/^>>>/m.test(text)) return true;
  if (/@\)\s*back\b/i.test(text)) return true;
  if (/my IP:\s*\d/i.test(text) && /\d\)\s*(send|receive)\s*-/i.test(text)) return true;
  return false;
}

async function dismissGuestInteractiveConsole(
  consolePage: Page,
  text: string,
): Promise<void> {
  await focusGuestConsole(consolePage);
  if (/press enter for menu/i.test(text)) {
    await consolePage.keyboard.press('Enter');
    return;
  }
  if (/@\)\s*back\b/i.test(text) || /Available interface/i.test(text) || /^>>>/m.test(text)) {
    await typeGuestConsoleCommand(consolePage, '@');
    await consolePage.keyboard.press('Enter');
    return;
  }
  const last = consoleLines(text).at(-1) ?? '';
  if (/select\s*:/i.test(text) || /select\s*:/i.test(last)
    || /golden image test scripts|\bmain\.sh\b/i.test(text)) {
    await typeGuestConsoleCommand(consolePage, '0');
    await consolePage.keyboard.press('Enter');
    return;
  }
  await consolePage.keyboard.press('Control+c');
  await consolePage.waitForTimeout(400);
  await consolePage.keyboard.press('Control+c');
}

function shouldRetryGuestConsole(error: unknown): boolean {
  if (!(error instanceof Error)) return false;
  return /게스트 셸 프롬프트|게스트 콘솔 프롬프트|프롬프트가 .* 안에|원격 콘솔|noVNC|명령을 입력하지|셸 프롬프트가 .* 준비/.test(
    error.message,
  );
}

/** login/shell/login 화면이 아닌 interactive UI에서 셸 프롬프트까지 복구한다. */
async function ensureGuestShellReady(consolePage: Page, timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const text = await readGuestConsoleText(consolePage);
    const state = guestConsoleState(text);
    if (state === 'shell') return;
    if (state === 'login' || state === 'password') {
      await consolePage.waitForTimeout(1_500);
      continue;
    }
    if (guestConsoleNeedsShellRecovery(text)) {
      await dismissGuestInteractiveConsole(consolePage, text);
      await consolePage.waitForTimeout(1_500);
      continue;
    }
    await consolePage.waitForTimeout(1_000);
  }
  throw new Error('게스트 셸 프롬프트가 없어 명령을 입력하지 못했습니다.');
}

async function ensureGuestShellReadyWithRetry(
  consolePage: Page,
  timeoutMs: number,
): Promise<void> {
  try {
    await ensureGuestShellReady(consolePage, timeoutMs);
  } catch (error) {
    if (!shouldRetryGuestConsole(error)) throw error;
    await focusGuestConsole(consolePage);
    await connectNoVncIfNeeded(consolePage);
    await ensureGuestShellReady(consolePage, timeoutMs);
  }
}

/**
 * 웹 콘솔을 연 뒤 로그인·셸까지 준비한다.
 * noVNC/프롬프트 준비가 실패하면 콘솔 창을 닫고 웹 콘솔 열기부터 한 번 더 시도한다.
 */
export async function openPreparedGuestConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  instanceRow: Locator | undefined,
  username: string,
  password: string,
): Promise<Page> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    let consolePage: Page | undefined;
    try {
      consolePage = await openInstanceWebConsole(
        page,
        context,
        instanceName,
        instanceRow,
        true,
      );
      await loginGuestConsole(consolePage, username, password);
      await ensureGuestShellReadyWithRetry(consolePage, 120_000);
      return consolePage;
    } catch (error) {
      lastError = error;
      await consolePage?.close().catch(() => undefined);
      if (attempt >= 2 || !shouldRetryGuestConsole(error)) {
        throw error;
      }
      await page.bringToFront();
      await page.waitForTimeout(1_000);
    }
  }
  throw lastError;
}

function levenshtein(left: string, right: string): number {
  const rows = Array.from({ length: left.length + 1 }, (_, index) => [index]);
  for (let column = 1; column <= right.length; column += 1) rows[0][column] = column;
  for (let row = 1; row <= left.length; row += 1) {
    for (let column = 1; column <= right.length; column += 1) {
      const cost = left[row - 1] === right[column - 1] ? 0 : 1;
      rows[row][column] = Math.min(
        rows[row - 1][column] + 1,
        rows[row][column - 1] + 1,
        rows[row - 1][column - 1] + cost,
      );
    }
  }
  return rows[left.length][right.length];
}

function fuzzyIncludes(haystack: string, needle: string): boolean {
  const normalized = haystack
    .toLowerCase()
    .replace(/1/g, 'l')
    .replace(/0/g, 'o')
    .replace(/_+(?=\s|$)/g, '');
  const expected = needle.toLowerCase();
  if (normalized.includes(expected)) return true;
  // OCR이 "upt ime"처럼 토큰 중간에 공백을 넣는 경우: 공백 제거 후 재비교
  const collapsedHay = normalized.replace(/\s+/g, '');
  const collapsedNeedle = expected.replace(/\s+/g, '');
  if (collapsedNeedle.length >= 3 && collapsedHay.includes(collapsedNeedle)) return true;
  const allowed = expected.length <= 6 ? 1 : 2;
  if (normalized.split(/[^a-z0-9./_-]+/).some(word => levenshtein(word, expected) <= allowed)) return true;
  // 공백이 끼고 글자도 잘못 읽힌 경우("upt ine"): 공백을 뺀 글자에서 같은 길이 구간마다 오타를 허용해 비교
  if (collapsedNeedle.length < 4) return false;
  for (let start = 0; start + collapsedNeedle.length <= collapsedHay.length; start += 1) {
    const segment = collapsedHay.slice(start, start + collapsedNeedle.length);
    if (levenshtein(segment, collapsedNeedle) <= allowed) return true;
  }
  return false;
}

/** OCR 입력 전처리 설정. CONSOLE_OCR_TAIL_PX=0이면 아래쪽 자르기를 끄고 화면 전체를 읽는다. */
const CONSOLE_OCR_SCALE = 2;
const CONSOLE_OCR_TAIL_PX = Number(process.env.CONSOLE_OCR_TAIL_PX ?? 400);
const CONSOLE_OCR_PREPROCESS = process.env.CONSOLE_OCR_PREPROCESS !== '0';

/** 마지막 OCR 입력 이미지와 결과. 화면이 그대로면 다시 인식하지 않고, 실패 증적에도 같이 남긴다. */
type ConsoleOcrResult = { page: Page; key: string; image: Buffer; text: string };
let lastConsoleOcr: ConsoleOcrResult | undefined;
let lastOriginalConsoleOcr: ConsoleOcrResult | undefined;
let lastLineConsoleOcr: (ConsoleOcrResult & { lines: Buffer[] }) | undefined;

/**
 * noVNC canvas를 OCR하기 좋은 이미지로 만든다.
 * 1) 글자가 있는 마지막 줄 기준으로 아래쪽만 자르고 2) 2배 확대 3) 흑백·이진화 4) 어두운 바탕이면 반전(흰 바탕·검은 글자).
 * canvas를 읽지 못하면 undefined를 돌려 원본 스크린샷으로 대체한다.
 */
async function captureConsoleForOcr(canvas: Locator): Promise<Buffer | undefined> {
  if (!CONSOLE_OCR_PREPROCESS) return undefined;
  const dataUrl = await canvas.evaluate((element, options) => {
    if (!(element instanceof HTMLCanvasElement)) return null;
    const context = element.getContext('2d');
    if (!context || element.width === 0 || element.height === 0) return null;
    const { width, height } = element;
    const source = context.getImageData(0, 0, width, height).data;
    const luminance = (index: number) => (
      0.299 * source[index] + 0.587 * source[index + 1] + 0.114 * source[index + 2]
    );

    let total = 0;
    for (let index = 0; index < source.length; index += 16) total += luminance(index);
    const darkBackground = total / (source.length / 16) < 128;

    // 글자가 있는 가장 아래 행을 찾는다(바탕과 밝기 차이가 큰 픽셀이 있는 행).
    let lastRow = height - 1;
    if (options.tailPx > 0) {
      lastRow = -1;
      for (let row = height - 1; row >= 0 && lastRow < 0; row -= 1) {
        for (let column = 0; column < width; column += 1) {
          const value = luminance((row * width + column) * 4);
          if (darkBackground ? value > 128 : value < 128) { lastRow = row; break; }
        }
      }
      if (lastRow < 0) lastRow = height - 1;
    }
    const bottom = Math.min(height, lastRow + 24);
    const top = options.tailPx > 0 ? Math.max(0, bottom - options.tailPx) : 0;
    const cropHeight = Math.max(1, bottom - top);

    const output = document.createElement('canvas');
    output.width = width * options.scale;
    output.height = cropHeight * options.scale;
    const outputContext = output.getContext('2d');
    if (!outputContext) return null;
    outputContext.imageSmoothingEnabled = true;
    outputContext.fillStyle = darkBackground ? '#000' : '#fff';
    outputContext.fillRect(0, 0, output.width, output.height);
    outputContext.drawImage(element, 0, top, width, cropHeight, 0, 0, output.width, output.height);

    const pixels = outputContext.getImageData(0, 0, output.width, output.height);
    const data = pixels.data;
    for (let index = 0; index < data.length; index += 4) {
      const value = 0.299 * data[index] + 0.587 * data[index + 1] + 0.114 * data[index + 2];
      const ink = darkBackground ? value > 110 : value < 145;
      const binary = ink ? 0 : 255;
      data[index] = binary;
      data[index + 1] = binary;
      data[index + 2] = binary;
      data[index + 3] = 255;
    }
    outputContext.putImageData(pixels, 0, 0);
    return output.toDataURL('image/png');
  }, { scale: CONSOLE_OCR_SCALE, tailPx: CONSOLE_OCR_TAIL_PX }).catch(() => null);
  if (!dataUrl) return undefined;
  return Buffer.from(dataUrl.slice(dataUrl.indexOf(',') + 1), 'base64');
}

export async function readGuestConsoleText(
  consolePage: Page,
  options: { original?: boolean } = {},
): Promise<string> {
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  const image = (options.original ? undefined : await captureConsoleForOcr(canvas))
    ?? await canvas.screenshot({ type: 'png' }).catch(() => consolePage.screenshot({ type: 'png' }));
  const key = createHash('sha1').update(image).digest('hex');
  // 화면이 바뀌지 않았으면 같은 결과가 나오므로 인식을 건너뛴다(대기 반복 중 시간 절약).
  const cached = options.original ? lastOriginalConsoleOcr : lastConsoleOcr;
  if (cached?.page === consolePage && cached.key === key) return cached.text;
  const worker = await guestConsoleOcr();
  const { data } = await worker.recognize(image);
  const result = { page: consolePage, key, image, text: data.text };
  if (options.original) lastOriginalConsoleOcr = result;
  else lastConsoleOcr = result;
  return data.text;
}

/** 원본 OCR의 줄 위치만 사용한다. 문자를 보정하지 않고 각 줄을 SINGLE_LINE으로 다시 읽는다. */
async function readGuestConsoleLines(consolePage: Page): Promise<string> {
  const original = lastOriginalConsoleOcr;
  if (!original || original.page !== consolePage) return '';
  if (lastLineConsoleOcr?.page === consolePage && lastLineConsoleOcr.key === original.key) {
    return lastLineConsoleOcr.text;
  }
  const worker = await guestConsoleOcr();
  const { data } = await worker.recognize(original.image, {}, { blocks: true });
  const boxes = (data.blocks ?? []).flatMap(block => block.paragraphs)
    .flatMap(paragraph => paragraph.lines).filter(line => line.text.trim())
    .map(line => line.bbox);
  const images = await consolePage.locator('canvas, #noVNC_canvas').first().evaluate(async (_element, args) => {
    const image = new Image();
    image.src = `data:image/png;base64,${args.image}`;
    await image.decode();
    return args.boxes.map(box => {
      const left = Math.max(0, box.x0 - 3);
      const top = Math.max(0, box.y0 - 3);
      const width = Math.min(image.width, box.x1 + 3) - left;
      const height = Math.min(image.height, box.y1 + 3) - top;
      const output = document.createElement('canvas');
      output.width = width + 24;
      output.height = height + 24;
      const context = output.getContext('2d')!;
      context.fillStyle = '#fff';
      context.fillRect(0, 0, output.width, output.height);
      context.drawImage(image, left, top, width, height, 12, 12, width, height);
      const pixels = context.getImageData(12, 12, width, height);
      let brightness = 0;
      for (let i = 0; i < pixels.data.length; i += 4) brightness += pixels.data[i];
      if (brightness / (width * height) < 128) {
        for (let i = 0; i < pixels.data.length; i += 4) {
          pixels.data[i] = 255 - pixels.data[i];
          pixels.data[i + 1] = 255 - pixels.data[i + 1];
          pixels.data[i + 2] = 255 - pixels.data[i + 2];
        }
        context.putImageData(pixels, 12, 12);
      }
      return output.toDataURL('image/png').split(',')[1];
    });
  }, { image: original.image.toString('base64'), boxes });
  const lines = images.map(image => Buffer.from(image, 'base64'));
  const texts: string[] = [];
  try {
    await worker.setParameters({ tessedit_pageseg_mode: PSM.SINGLE_LINE });
    for (const image of lines) texts.push((await worker.recognize(image)).data.text.trim());
  } finally {
    // 같은 worker를 쓰는 다른 모듈에 한 줄 설정이 남지 않도록 반드시 복원한다.
    await worker.setParameters({ tessedit_pageseg_mode: PSM.SINGLE_BLOCK });
  }
  const text = texts.join('\n');
  lastLineConsoleOcr = { ...original, text, lines };
  return text;
}

/** 전처리 → 원본 → 선택적으로 한 줄 OCR. 명령은 재실행하지 않는다. */
export async function waitForGuestConsoleText(
  consolePage: Page,
  expected: RegExp,
  options: { timeoutMs?: number; message?: string; evidenceLabel?: string; retryLines?: boolean } = {},
): Promise<void> {
  const timeout = options.timeoutMs ?? 60_000;
  const deadline = Date.now() + timeout;
  const matches = (text: string) => {
    expected.lastIndex = 0;
    return expected.test(text);
  };
  let processed = '';
  let original = '';
  try {
    while (Date.now() < deadline) {
      processed = await readGuestConsoleText(consolePage);
      if (matches(processed)) return;
      original = await readGuestConsoleText(consolePage, { original: true });
      if (matches(original)) return;
      if (options.retryLines && matches(await readGuestConsoleLines(consolePage))) return;
      const remaining = deadline - Date.now();
      if (remaining > 0) await consolePage.waitForTimeout(Math.min(2_000, remaining));
    }
    throw new Error(`${options.message ?? '게스트 콘솔에서 기대한 결과를 확인하지 못했습니다.'} (${timeout / 1000}초)\n`
      + `전처리 OCR 마지막 줄:\n${consoleLines(processed).slice(-6).join('\n')}\n`
      + `원본 OCR 마지막 줄:\n${consoleLines(original).slice(-6).join('\n')}`);
  } catch (error) {
    // 호출부 finally에서 콘솔이 닫히기 전에 원본·OCR 입력·각 인식 결과를 저장한다.
    await attachConsoleEvidence(consolePage, options.evidenceLabel ?? 'guest-console-text-unconfirmed', processed);
    throw error;
  }
}

async function waitForGuestConsoleState(
  consolePage: Page,
  timeoutMs: number,
): Promise<'shell' | 'login' | 'password' | 'unknown'> {
  const deadline = Date.now() + timeoutMs;
  let state: 'shell' | 'login' | 'password' | 'unknown' = 'unknown';
  while (Date.now() < deadline) {
    state = guestConsoleState(await readGuestConsoleText(consolePage));
    if (state !== 'unknown') return state;
    await consolePage.waitForTimeout(1_000);
  }
  return state;
}

const DEFAULT_GUEST_SHELL_WAIT_MS = 5 * 60_000;

/** Live/Cold 마이그레이션 직후 등 셸 프롬프트가 준비될 때까지 기다린다 (기본 최대 5분). */
export async function waitForGuestConsoleShell(
  consolePage: Page,
  timeoutMs = DEFAULT_GUEST_SHELL_WAIT_MS,
): Promise<void> {
  const { expect } = await import('@playwright/test');
  await expect.poll(async () => (
    guestConsoleState(await readGuestConsoleText(consolePage)) === 'shell'
  ), {
    timeout: timeoutMs,
    intervals: [2_000, 3_000, 5_000],
    message: `게스트 콘솔 셸 프롬프트가 ${Math.round(timeoutMs / 60_000)}분 안에 준비되어야 합니다.`,
  }).toBe(true);
}

async function typeVisibleConsoleText(consolePage: Page, text: string): Promise<void> {
  const token = text.split(/\s+/)[0] ?? text;
  let lastLine = '';
  const maxAttempts = 8;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    await typeGuestConsoleCommand(consolePage, text);
    await consolePage.waitForTimeout(attempt <= 2 ? 500 : 1_200);
    const lines = consoleLines(await readGuestConsoleText(consolePage));
    lastLine = lines.at(-1) ?? '';
    if (fuzzyIncludes(lines.slice(-3).join(' '), token)) return;
    // 실행 중 콘솔 창에서 Alt+Tab 등을 누르면 Alt를 뗀 신호가 VM에 안 가서 Alt가 눌린 채 남는다.
    // 그러면 글자가 "^[p^[i…"(Alt+글자)로 들어가고 Alt+p가 bash 검색(":")을 연다.
    // Alt를 한 번 눌렀다 떼서 풀고, Ctrl+G로 bash 검색 모드를 빠져나온다.
    await consolePage.keyboard.press('AltLeft');
    await consolePage.keyboard.press('AltRight');
    await consolePage.keyboard.press('Control+g');
    await consolePage.waitForTimeout(200);
    // echo가 깨졌으면 줄을 비우고 다시 입력한다.
    await consolePage.keyboard.press('Control+u');
    await consolePage.waitForTimeout(400);
    if (attempt >= 4) {
      await consolePage.keyboard.press('Control+c');
      await consolePage.waitForTimeout(200);
      await consolePage.keyboard.press('Control+u');
      await consolePage.waitForTimeout(200);
    }
  }
  throw new Error(`콘솔 입력 "${text}"가 화면에 보이지 않습니다. 마지막 줄: ${lastLine}`);
}

function consoleExpectation(command: string): RegExp | undefined {
  const direct = CONSOLE_EXPECTATION[command];
  if (direct) return direct;
  const parts = command.split(/\s*&&\s*/);
  for (let index = parts.length - 1; index >= 0; index -= 1) {
    const expected = CONSOLE_EXPECTATION[parts[index]?.trim() ?? ''];
    if (expected) return expected;
  }
  return undefined;
}

function chainSuccessMarker(line: string): boolean {
  if (/echo|&&/.test(line)) return false;
  return /c[^a-z]*i[^a-z]*n[^a-z]*d[^a-z]*e[^a-z]*r[^a-z]*[o0][^a-z]*k/i.test(line);
}

function chainMarkerPrinted(lines: string[]): boolean {
  return lines.some(chainSuccessMarker);
}

async function attachConsoleEvidence(
  consolePage: Page,
  label: string,
  ocrText: string,
): Promise<void> {
  try {
    const info = test.info();
    const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
    const image = await canvas.screenshot({ type: 'png' }).catch(() => consolePage.screenshot({ type: 'png' }));
    await info.attach(`${label}.png`, { body: image, contentType: 'image/png' });
    await info.attach(`${label}-ocr.txt`, { body: ocrText.slice(-8_000), contentType: 'text/plain' });
    // OCR이 실제로 읽은 전처리 이미지. 인식 실패인지 실제 결함인지 구분할 때 원본과 비교한다.
    if (lastConsoleOcr?.page === consolePage) {
      await info.attach(`${label}-ocr-input.png`, { body: lastConsoleOcr.image, contentType: 'image/png' });
    }
    if (lastOriginalConsoleOcr?.page === consolePage) {
      await info.attach(`${label}-original-ocr-input.png`, { body: lastOriginalConsoleOcr.image, contentType: 'image/png' });
      await info.attach(`${label}-original-ocr.txt`, { body: lastOriginalConsoleOcr.text.slice(-8_000), contentType: 'text/plain' });
    }
    if (lastLineConsoleOcr?.page === consolePage && lastLineConsoleOcr.key === lastOriginalConsoleOcr?.key) {
      await info.attach(`${label}-line-ocr.txt`, { body: lastLineConsoleOcr.text, contentType: 'text/plain' });
      for (const [index, image] of lastLineConsoleOcr.lines.entries()) {
        await info.attach(`${label}-line-${index + 1}.png`, { body: image, contentType: 'image/png' });
      }
    }
  } catch {
    // 테스트 밖이거나 첨부가 실패해도 본 에러를 가리지 않는다.
  }
}

async function assertGuestConsoleResult(
  consolePage: Page,
  command: string,
  options: { timeoutMs?: number; requireIdleShell?: boolean } = {},
): Promise<void> {
  const expected = consoleExpectation(command);
  const deadline = Date.now() + (options.timeoutMs ?? (expected ? 15_000 : 1_000));
  const commandMarker = command.slice(0, 20);
  let sawCommand = !options.requireIdleShell;
  let recent = '';
  while (Date.now() < deadline) {
    const text = await readGuestConsoleText(consolePage);
    const lines = consoleLines(text);
    recent = lines.slice(-12).join('\n');
    if (CONSOLE_FAILURE.test(recent)) {
      await attachConsoleEvidence(consolePage, 'guest-console-command-failed', recent);
      throw new Error(`게스트 콘솔 명령 "${command}"이 실패했습니다.\n${recent}`);
    }
    // chained 명령은 && echo CINDER_OK 출력이 성공이다. @ 프롬프트 OCR에 묶지 않는다.
    if (options.requireIdleShell && chainMarkerPrinted(lines)) return;
    if (recent.includes(commandMarker) || (expected?.test(recent) ?? false)) sawCommand = true;
    const idle = !options.requireIdleShell || looksLikeShellPrompt(lines.at(-1) ?? '');
    if (sawCommand && idle && (!expected || expected.test(recent))) return;
    await consolePage.waitForTimeout(1_000);
  }
  if (expected || options.requireIdleShell) {
    await attachConsoleEvidence(consolePage, 'guest-console-command-unconfirmed', recent);
    throw new Error(`게스트 콘솔 명령 "${command}" 결과를 화면에서 확인하지 못했습니다.\n${recent}`);
  }
}

export type GuestLoginOptions = {
  /** login:과 Password:가 보인 뒤에만 입력한다. 글자 간격은 유지한다. */
  waitForPrompts?: boolean;
  /** 로그인 프롬프트가 나타날 때까지 기다리는 상한. 보이면 바로 입력한다. */
  promptTimeoutMs?: number;
};

/** 새 콘솔이 로그인 화면이면 로그인하고, 이미 셸이면 그대로 둔다. */
export async function loginGuestConsoleIfPrompted(
  consolePage: Page,
  username: string | undefined,
  password: string | undefined,
  options: GuestLoginOptions = {},
): Promise<void> {
  let state = await waitForGuestConsoleState(consolePage, 15_000);
  if (state === 'unknown') {
    try {
      await ensureGuestShellReady(consolePage, 30_000);
      state = guestConsoleState(await readGuestConsoleText(consolePage));
    } catch {
      // login 화면으로 넘어갔을 수 있으므로 한 번 더 본다.
      state = await waitForGuestConsoleState(consolePage, 5_000);
    }
  }
  if (state !== 'login' && state !== 'password') return;
  if (!username || !password) {
    throw new Error('게스트 콘솔 로그인에 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }
  await loginGuestConsole(consolePage, username, password, options);
}

async function waitForGuestLoginState(
  consolePage: Page,
  accepted: ReadonlyArray<'login' | 'password' | 'shell'>,
  timeoutMs: number,
): Promise<'login' | 'password' | 'shell'> {
  const deadline = Date.now() + timeoutMs;
  let state: 'login' | 'password' | 'shell' | 'unknown' = 'unknown';
  let lastText = '';
  while (Date.now() < deadline) {
    lastText = await readGuestConsoleText(consolePage);
    if (CONSOLE_FAILURE.test(lastText)) {
      await attachConsoleEvidence(consolePage, 'guest-console-login-failed', lastText);
      throw new Error(`게스트 콘솔 로그인이 실패했습니다.\n${consoleLines(lastText).slice(-8).join('\n')}`);
    }
    state = guestConsoleState(lastText);
    if (state !== 'unknown' && accepted.includes(state)) return state;
    await consolePage.waitForTimeout(1_000);
  }
  await attachConsoleEvidence(consolePage, 'guest-console-state-timeout', lastText);
  throw new Error(
    `게스트 콘솔이 ${accepted.join(' 또는 ')} 상태가 ${Math.round(timeoutMs / 1000)}초 안에 되지 않았습니다. 마지막 상태: ${state}`,
  );
}

/** noVNC 콘솔의 로그인 프롬프트에 게스트 계정 정보를 입력한다. */
export async function loginGuestConsole(
  consolePage: Page,
  username: string,
  password: string,
  options: GuestLoginOptions = {},
): Promise<void> {
  await focusGuestConsole(consolePage);
  let state = await waitForGuestConsoleState(consolePage, 5_000);
  if (state === 'unknown') {
    try {
      await ensureGuestShellReadyWithRetry(consolePage, 30_000);
      state = guestConsoleState(await readGuestConsoleText(consolePage));
    } catch {
      state = await waitForGuestConsoleState(consolePage, 3_000);
    }
  }
  if (state === 'shell') return;

  await consolePage.keyboard.press('Enter');
  if (!options.waitForPrompts) {
    await consolePage.waitForTimeout(3_000);
    await consolePage.keyboard.type(username, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    await consolePage.waitForTimeout(2_000);
    await consolePage.keyboard.type(password, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    await consolePage.waitForTimeout(5_000);
    return;
  }

  const promptTimeoutMs = options.promptTimeoutMs ?? 30_000;
  state = await waitForGuestLoginState(consolePage, ['login', 'password', 'shell'], promptTimeoutMs);
  if (state === 'shell') return;
  if (state === 'login') {
    await consolePage.keyboard.type(username, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    state = await waitForGuestLoginState(consolePage, ['password'], promptTimeoutMs);
  }
  await consolePage.keyboard.type(password, { delay: 100 });
  await consolePage.keyboard.press('Enter');
  await waitForGuestLoginState(consolePage, ['shell'], promptTimeoutMs);
}

export type GuestConsoleCommandOptions = {
  /** Shift 조합이 아닌 연속 글자를 한 번에 입력해 slowMo 대기를 줄인다. 기본값 false(한 글자씩). */
  fastTyping?: boolean;
  /** SSL 검증처럼 긴 명령에서 문자·Shift 입력 유실을 줄일 간격. 기본 동작은 유지한다. */
  typingDelayMs?: number;
  /** 같은 셸에서 && 로 이어서 실행한다. 각 명령은 그대로 실행되고, 화면 확인은 줄이 끝난 뒤 한 번만 한다. */
  chain?: boolean;
};

/** 로그인된 noVNC 콘솔에서 명령을 차례로 실행한다. */
export async function runGuestConsoleCommands(
  consolePage: Page,
  commands: readonly string[],
  extraEnterAfterLastMs?: number,
  options: GuestConsoleCommandOptions = {},
): Promise<void> {
  await focusGuestConsole(consolePage);
  const chained = options.chain === true && commands.length > 1;
  const queue = chained ? [`${commands.join(' && ')} && echo CINDER_OK`] : commands;
  if (!options.fastTyping) {
    const trimmed = commands.map(command => command.trim());
    const menuKeysOnly = trimmed.length > 0 && trimmed.every(command => /^\d+$/.test(command));
    const startsMainSh = trimmed.some(command => (
      /^bash main\.sh$/i.test(command) || /^\.?\/?main\.sh\b/.test(command)
    ));
    const text = await readGuestConsoleText(consolePage);
    const inMenu = guestConsoleNeedsShellRecovery(text);

    if (menuKeysOnly) {
      if (!inMenu) await ensureGuestShellReadyWithRetry(consolePage, 60_000);
    } else if (startsMainSh && inMenu) {
      // main.sh 메뉴 안에서 하위 항목을 고르는 흐름
    } else {
      await ensureGuestShellReadyWithRetry(consolePage, 60_000);
    }
  }
  for (let index = 0; index < queue.length; index += 1) {
    const command = queue[index];
    if (options.fastTyping) {
      await typeGuestConsoleCommand(consolePage, command, true, options.typingDelayMs);
    } else if (chained) {
      await typeGuestConsoleCommand(consolePage, command);
    } else {
      await typeVisibleConsoleText(consolePage, command);
    }
    await consolePage.keyboard.press('Enter');
    if (extraEnterAfterLastMs !== undefined && index === queue.length - 1) {
      await consolePage.waitForTimeout(extraEnterAfterLastMs);
      await consolePage.keyboard.press('Enter');
    }
    if (chained) {
      await assertGuestConsoleResult(consolePage, command, {
        timeoutMs: 180_000,
        requireIdleShell: true,
      });
      continue;
    }
    await consolePage.waitForTimeout(1_500);
    if (!options.fastTyping) {
      await assertGuestConsoleResult(consolePage, command);
    }
  }
  if (!chained) await consolePage.waitForTimeout(3_000);
}

const SHIFTED_CONSOLE_KEYS: Readonly<Record<string, string>> = {
  '!': 'Shift+Digit1',
  '@': 'Shift+Digit2',
  '#': 'Shift+Digit3',
  '$': 'Shift+Digit4',
  '%': 'Shift+Digit5',
  '^': 'Shift+Digit6',
  '&': 'Shift+Digit7',
  '*': 'Shift+Digit8',
  '(': 'Shift+Digit9',
  ')': 'Shift+Digit0',
  '_': 'Shift+Minus',
  '+': 'Shift+Equal',
  '{': 'Shift+BracketLeft',
  '}': 'Shift+BracketRight',
  '|': 'Shift+Backslash',
  ':': 'Shift+Semicolon',
  '"': 'Shift+Quote',
  '<': 'Shift+Comma',
  '>': 'Shift+Period',
  '?': 'Shift+Slash',
  '~': 'Shift+Backquote',
};

async function typeGuestConsoleCommand(
  consolePage: Page,
  command: string,
  fastTyping = false,
  typingDelayMs?: number,
): Promise<void> {
  // fastTyping: slowMo는 키보드 호출마다 적용되므로 연속 글자를 묶어 입력한다. 키 순서는 같다.
  // 그 외에는 일반 문자를 40ms 간격으로 묶어 입력하고, Shift 문자는 개별로 누른다.
  let pending = '';
  const flushPending = async () => {
    if (!pending) return;
    if (fastTyping) {
      await consolePage.keyboard.type(pending, { delay: typingDelayMs ?? 0 });
    } else {
      await consolePage.keyboard.type(pending, { delay: 40 });
    }
    pending = '';
  };
  for (const character of command) {
    const shiftedKey = SHIFTED_CONSOLE_KEYS[character];
    if (!shiftedKey) {
      pending += character;
      continue;
    }
    await flushPending();
    await consolePage.keyboard.press(shiftedKey, typingDelayMs === undefined ? undefined : { delay: typingDelayMs });
  }
  await flushPending();
}
