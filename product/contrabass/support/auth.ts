import { createReadStream, createWriteStream, openSync } from 'node:fs';
import { createInterface } from 'node:readline/promises';
import { expect, type Locator, type Page } from '@playwright/test';
import { loginWithCredentials } from '../../../common/login/login';
import { trackContrabassReads } from './api-activity';
import { TEST_ENV } from './env';
import { switchContrabassProject } from './project';
import {
  disableCloudViewAutoPopup,
  isSuccessfulReturnCode,
  waitForContrabassReady,
} from '../ui/screen';

const AUTHENTICATED_UI_SELECTOR = '.btn-navigator .name-sub, #okestro-contrabass, a[href^="/contrabass/"]';

function getStartScreenResetDialog(page: Page): Locator {
  return page
    .getByRole('dialog')
    .filter({ hasText: /시작 화면 재설정|시작화면 재설정/ })
    .first();
}

type LoginOptions = {
  allowStartScreenReset?: boolean;
};

const START_SCREEN_PREREQUISITE_ERROR =
  '[Auth] 시작 화면 재설정이 필요합니다. INT-CON-001을 먼저 실행해 시작 화면을 설정하세요.';

async function openContrabassDashboard(
  page: Page,
  allowStartScreenReset: boolean,
): Promise<void> {
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    await page.goto('/contrabass/dashboard', { waitUntil: 'load' });
    const authenticatedUi = page.locator(AUTHENTICATED_UI_SELECTOR).first();
    const resetModal = getStartScreenResetDialog(page);
    const loginInput = page.locator('input[name="username"]').first();

    let destination: 'dashboard' | 'reset' | 'login' | undefined;
    const deadline = Date.now() + 120000;
    while (Date.now() < deadline) {
      if (
        new URL(page.url()).pathname.includes('/login')
        && await loginInput.isVisible().catch(() => false)
      ) {
        destination = 'login';
        break;
      }
      if (await resetModal.isVisible().catch(() => false)) {
        destination = 'reset';
        break;
      }
      if (await authenticatedUi.isVisible().catch(() => false)) {
        destination = 'dashboard';
        break;
      }
      await page.waitForTimeout(500);
    }

    if (!destination) {
      throw new Error('[Auth] CONTRABASS 대시보드 또는 시작 화면 재설정 화면이 120초 안에 나타나지 않았습니다.');
    }

    if (destination === 'login') {
      throw new Error('[Auth] 로그인 후 CONTRABASS 대시보드로 이동하지 못했습니다.');
    }

    if (destination === 'dashboard') {
      await page.waitForURL(url => url.pathname.startsWith('/contrabass/'), { timeout: 60000 });
      await waitForContrabassReady(page);
      return;
    }

    if (!allowStartScreenReset) throw new Error(START_SCREEN_PREREQUISITE_ERROR);
    await configureStartScreenToContrabass(page);
  }

  throw new Error('[Auth] 시작 화면을 저장한 후에도 CONTRABASS 대시보드에 진입하지 못했습니다.');
}

type ProviderOption = {
  label: string;
  row: Locator;
};

async function promptProviderSelection(options: ProviderOption[]): Promise<number> {
  let inputFd: number;
  let outputFd: number;
  try {
    inputFd = openSync('/dev/tty', 'r');
    outputFd = openSync('/dev/tty', 'w');
  } catch {
    throw new Error(
      `[Auth] 시작 화면 공급자 선택이 필요하지만 대화형 터미널을 사용할 수 없습니다. 선택 가능한 공급자: ${options.map(option => option.label).join(', ')}`,
    );
  }

  const input = createReadStream('/dev/tty', { fd: inputFd, autoClose: true });
  const output = createWriteStream('/dev/tty', { fd: outputFd, autoClose: true });
  const prompt = createInterface({ input, output });

  try {
    output.write('\n[Auth] 시작 화면 재설정이 필요합니다.\n');
    output.write('선택 가능한 CONTRABASS 공급자:\n');
    options.forEach((option, index) => {
      output.write(`  ${index + 1}) ${option.label}\n`);
    });

    while (true) {
      const answer = (await prompt.question(`시작 화면으로 사용할 공급자 번호 (1-${options.length}): `)).trim();
      const selected = Number(answer);
      if (Number.isInteger(selected) && selected >= 1 && selected <= options.length) {
        return selected - 1;
      }
      output.write(`[Auth] 1부터 ${options.length} 사이의 번호를 입력해 주세요.\n`);
    }
  } finally {
    prompt.close();
    input.destroy();
    output.end();
  }
}

function selectProviderByEnvironment(options: ProviderOption[]): number | undefined {
  if (!TEST_ENV.providerName) return undefined;
  const normalize = (value: string) => value.replace(/\s+/g, ' ').trim().toLocaleLowerCase();
  const expected = normalize(TEST_ENV.providerName);
  const selectedIndex = options.findIndex(option => {
    const actual = normalize(option.label);
    return actual === expected || actual.replace(/\s*\d+$/, '') === expected;
  });
  if (selectedIndex === -1) {
    throw new Error(
      `[Auth] PROVIDER_NAME=${JSON.stringify(TEST_ENV.providerName)}과 일치하는 CONTRABASS 공급자가 없습니다. 선택 가능: ${options.map(option => option.label).join(', ')}`,
    );
  }
  return selectedIndex;
}

async function collectProviderOptions(modal: Locator): Promise<ProviderOption[]> {
  const providerRows = modal.locator('tbody tr:visible:has(.ant-table-row-expand-icon)');
  try {
    await expect(providerRows.first()).toBeVisible({ timeout: 30000 });
  } catch {
    const unavailableMessage = modal.getByText(/접근 가능한 테넌트가 없습니다/).first();
    if (await unavailableMessage.isVisible().catch(() => false)) {
      throw new Error('[Auth] CONTRABASS에서 접근 가능한 공급자 또는 테넌트가 없습니다. 관리자에게 권한을 확인해 주세요.');
    }
    throw new Error('[Auth] 시작 화면 재설정 화면에서 선택 가능한 CONTRABASS 공급자 목록을 찾지 못했습니다.');
  }

  const options: ProviderOption[] = [];
  for (let index = 0; index < await providerRows.count(); index += 1) {
    const row = providerRows.nth(index);
    const providerCell = row.getByRole('cell').nth(1);
    const labelBeforeProjectCount = await providerCell.evaluate((cell) => {
      const separator = cell.querySelector('[role="separator"], .ant-divider');
      if (!separator) return '';
      const range = document.createRange();
      range.selectNodeContents(cell);
      range.setEndBefore(separator);
      return range.toString();
    }).catch(() => '');
    const rawLabel = labelBeforeProjectCount || await providerCell.innerText();
    const label = rawLabel
      .replace(/\s+/g, ' ')
      .replace(/\s*\d+$/, '')
      .trim();
    if (label) options.push({ label, row });
  }
  return options;
}

async function selectProviderAllProjects(modal: Locator, option: ProviderOption): Promise<void> {
  const providerRows = modal.locator('tbody tr:visible:has(.ant-table-row-expand-icon)');

  // 다른 공급자의 하위 프로젝트가 섞이지 않도록 열린 행을 모두 접은 뒤 선택한 공급자만 펼친다.
  for (let index = 0; index < await providerRows.count(); index += 1) {
    const expandButton = providerRows.nth(index).locator('.ant-table-row-expand-icon').first();
    const className = await expandButton.getAttribute('class') || '';
    const ariaExpanded = await expandButton.getAttribute('aria-expanded');
    if (className.includes('expanded') || ariaExpanded === 'true') {
      await expandButton.click();
    }
  }

  const selectedExpandButton = option.row.locator('.ant-table-row-expand-icon').first();
  await expect(selectedExpandButton).toBeVisible({ timeout: 10000 });
  await selectedExpandButton.click();

  const allProjectsRow = modal
    .locator('tbody tr:visible')
    .filter({ hasText: /^\s*전체 프로젝트(?:\s|$)/ })
    .first();
  await expect(allProjectsRow).toBeVisible({ timeout: 10000 });

  const radioControl = allProjectsRow.locator('label.ant-radio-wrapper, .ant-radio-wrapper, input[type="radio"]').first();
  await expect(radioControl).toBeVisible({ timeout: 5000 });
  await radioControl.click();
  await expect(allProjectsRow.locator('input[type="radio"]').first()).toBeChecked({ timeout: 5000 });
}

/**
 * 로그인 직후 상단 프로젝트를 PROJECT_NAME으로 맞춘다. 스크립트는 이 프로젝트 화면을 전제로 한다
 * (보안 그룹·포트 생성 폼의 프로젝트 자동 입력, 프로젝트 대시보드 등).
 * 저장된 시작 화면이 「전체 프로젝트」나 다른 프로젝트여도 바로잡는다. 이미 같으면 이름만 읽고 끝난다.
 * 프로젝트가 아직 없으면(INT-CON-001이 만들기 전) 로그만 남기고 현재 프로젝트로 진행한다.
 */
async function ensureDefaultProject(page: Page): Promise<void> {
  if (!TEST_ENV.projectName) return;
  const header = page.locator('.btn-navigator .name-sub').first();
  const before = (await header.innerText({ timeout: 2_000 }).catch(() => '')).trim();
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    try {
      await switchContrabassProject(page, TEST_ENV.projectName);
      // 전환 함수의 준비 확인은 「전체 프로젝트」도 통과시키므로 상단 이름이 실제로 바뀌었는지 따로 본다.
      await expect(header, `상단 프로젝트가 ${TEST_ENV.projectName}(으)로 바뀌지 않았습니다.`)
        .toHaveText(TEST_ENV.projectName, { timeout: 10_000 });
      const after = (await header.innerText({ timeout: 5_000 }).catch(() => '')).trim();
      if (before !== after) {
        console.log(` >> 상단 프로젝트를 ${before || '(확인 전)'}에서 ${after}(으)로 맞췄습니다.`);
      }
      return;
    } catch (error) {
      await page.keyboard.press('Escape').catch(() => undefined);
      if (attempt === 1) {
        // 프로젝트 선택 창 클릭이 가끔 막힌다(2026-12-02 1회). 대시보드에서 한 번 더 시도한다.
        await page.goto('/contrabass/dashboard', { waitUntil: 'domcontentloaded' }).catch(() => undefined);
        continue;
      }
      const reason = (error instanceof Error ? error.message : String(error)).split('\n')[0];
      console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}(으)로 바꾸지 못해 현재 프로젝트로 진행합니다: ${reason}`);
    }
  }
}

/** ID / 비밀번호 / OTP 로그인 */
export async function performLogin(page: Page, options: LoginOptions = {}): Promise<void> {
  const allowStartScreenReset = options.allowStartScreenReset ?? false;
  trackContrabassReads(page);
  await loginWithCredentials(page);

  const mandatoryResetModal = getStartScreenResetDialog(page);
  if (await mandatoryResetModal.isVisible().catch(() => false)) {
    if (!allowStartScreenReset) throw new Error(START_SCREEN_PREREQUISITE_ERROR);
    await configureStartScreenToContrabass(page);
  }

  await openContrabassDashboard(page, allowStartScreenReset);
  await ensureDefaultProject(page);
}

/** 만료 안내 모달이 떠 있으면 [연장]을 눌러 UI 세션을 이어간다. */
export async function extendContrabassSessionIfPrompted(page: Page): Promise<boolean> {
  const dialog = page.getByRole('dialog').filter({ visible: true })
    .filter({ hasText: /로그인 시간이 만료|계속 작업하시려면/ }).last();
  if (!await dialog.isVisible().catch(() => false)) return false;

  const extend = dialog.getByRole('button', { name: '연장', exact: true });
  if (!await extend.isVisible().catch(() => false)) return false;

  await extend.click();
  await expect(dialog).toBeHidden({ timeout: 10_000 });
  return true;
}

function contrabassReturnPath(page: Page): string | undefined {
  try {
    const url = new URL(page.url());
    if (url.pathname.includes('/login')) return undefined;
    if (!url.pathname.startsWith('/contrabass/')) return undefined;
    return `${url.pathname}${url.search}${url.hash}`;
  } catch {
    return undefined;
  }
}

async function hasContrabassAccessToken(page: Page): Promise<boolean> {
  return Boolean((await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value);
}

/** TC 실행 중 API 헤더의 Bearer 값을 최신 accessToken 쿠키와 맞춘다. */
export async function syncContrabassBearerFromCookie(
  page: Page,
  headers: Record<string, string>,
): Promise<void> {
  const accessToken = (await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value;
  if (accessToken) {
    headers.authorization = `Bearer ${accessToken}`;
  }
}

/** TC 본문 실행 중: [연장]과 쿠키 기반 Bearer 동기화만 한다. */
export async function softenContrabassAuthDuringTest(
  page: Page,
  headers?: Record<string, string>,
): Promise<void> {
  await extendContrabassSessionIfPrompted(page);
  if (headers) {
    await syncContrabassBearerFromCookie(page, headers);
  }
}

export type RecoverContrabassSessionOptions = {
  /** true면 토큰이 남아 있어도 재로그인 후 복귀한다. */
  force?: boolean;
};

/**
 * [연장] → 필요 시 재로그인. Contrabass 화면이었으면 같은 URL로 되돌린다.
 */
export async function recoverContrabassSession(
  page: Page,
  options: RecoverContrabassSessionOptions = {},
): Promise<void> {
  if (page.isClosed()) return;

  const resumeAt = contrabassReturnPath(page);

  if (await extendContrabassSessionIfPrompted(page)) return;

  const onLogin = new URL(page.url()).pathname.includes('/login');
  if (!options.force && !onLogin && await hasContrabassAccessToken(page)) return;

  await loginWithCredentials(page);
  if (resumeAt) {
    // 프로젝트를 바꾸면 화면이 이동할 수 있으므로 먼저 맞춘 뒤 원래 화면으로 돌아간다.
    // 재설정 창·로그인 화면이면 맞추지 않는다(기존처럼 원래 화면 이동·준비 확인에서 드러나게 둔다).
    if (await page.locator(AUTHENTICATED_UI_SELECTOR).first().isVisible().catch(() => false)
      && !await getStartScreenResetDialog(page).isVisible().catch(() => false)) {
      await ensureDefaultProject(page);
    }
    await page.goto(resumeAt, { waitUntil: 'load' });
    await waitForContrabassReady(page);
  } else {
    await openContrabassDashboard(page, false);
    await ensureDefaultProject(page);
  }
  await disableCloudViewAutoPopup(page).catch(() => undefined);
}

/** 장시간 스위트 실행 중 만료된 UI/API 세션을 같은 계정으로 다시 연다. */
export async function refreshContrabassSession(page: Page): Promise<void> {
  await recoverContrabassSession(page, { force: true });
}

/**
 * 로그인 직후 필수 재설정 모달에서 CONTRABASS - 전체 프로젝트로 설정 및 저장
 */
export async function configureStartScreenToContrabass(page: Page): Promise<void> {
  const resetModal = getStartScreenResetDialog(page);

  // 로그인 직후 강제 재설정 모달이 늦게 나타나는 경우를 기다린다.
  await resetModal.waitFor({ state: 'visible', timeout: 10000 }).catch(() => {});

  if (!await resetModal.isVisible().catch(() => false)) {
    return;
  }

  const contrabassTab = resetModal.getByRole('tab', { name: 'CONTRABASS', exact: true });
  await expect(contrabassTab).toBeVisible({ timeout: 30000 });
  if (await contrabassTab.getAttribute('aria-selected') !== 'true') {
    await contrabassTab.click();
  }

  const providers = await collectProviderOptions(resetModal);
  if (providers.length === 0) {
    throw new Error('[Auth] 시작 화면으로 선택할 수 있는 CONTRABASS 공급자가 없습니다.');
  }

  const selectedIndex = selectProviderByEnvironment(providers) ?? await promptProviderSelection(providers);
  const selectedProvider = providers[selectedIndex];
  await selectProviderAllProjects(resetModal, selectedProvider);

  const saveButton = resetModal.getByRole('button', { name: '저장', exact: true });
  await expect(saveButton).toBeEnabled({ timeout: 10000 });
  const responsePromise = page.waitForResponse(
    response => response.request().method() === 'PUT'
      && /\/v1\/bootfactory\/api\/user\/first-page(?:\?|$)/.test(response.url()),
    { timeout: 30000 },
  );
  await saveButton.click();
  const response = await responsePromise;
  if (!response.ok()) {
    throw new Error(`[Auth] 시작 화면 저장 요청이 실패했습니다. HTTP ${response.status()}`);
  }
  const contentType = response.headers()['content-type'] || '';
  if (contentType.includes('application/json')) {
    const payload = await response.json() as { returnCode?: string | number };
    if (!isSuccessfulReturnCode(payload.returnCode)) {
      throw new Error(`[Auth] 시작 화면 저장 returnCode가 실패입니다: ${JSON.stringify(payload)}`);
    }
  }
  await expect(resetModal).toBeHidden({ timeout: 30000 });
}
