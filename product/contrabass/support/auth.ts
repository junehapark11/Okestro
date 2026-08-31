import { createReadStream, createWriteStream, openSync } from 'node:fs';
import { createInterface } from 'node:readline/promises';
import { expect, type Locator, type Page } from '@playwright/test';
import { selectLanguage } from '../../../common/utils/actions';
import { TEST_ENV } from './env';
import { isSuccessfulReturnCode } from './api-response.mjs';
import { waitForContrabassReady } from '../utils';

const OTP_INPUT_SELECTOR =
  'input[placeholder*="verification code"], input[placeholder*="인증"], input[placeholder*="otp"], input[placeholder*="OTP"]';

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
  '[Auth] 시작 화면 재설정이 필요합니다. INT_CON_001을 먼저 실행해 시작 화면을 설정하세요.';
const SESSION_EXPIRED_ERROR =
  '[Auth] Contrabass 인증 세션이 만료되었습니다. 테스트를 다시 실행해 로그인해 주세요.';

async function openContrabassDashboard(
  page: Page,
  allowStartScreenReset: boolean,
  requireStoredSession = false,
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
      throw new Error(requireStoredSession
        ? SESSION_EXPIRED_ERROR
        : '[Auth] 로그인 후 CONTRABASS 대시보드로 이동하지 못했습니다.');
    }

    if (destination === 'dashboard') {
      await page.waitForURL(url => url.pathname.startsWith('/contrabass/'), { timeout: 60000 });
      await waitForContrabassReady(page);
      return;
    }

    if (!allowStartScreenReset) throw new Error(START_SCREEN_PREREQUISITE_ERROR);
    console.log(`[Auth] Start screen reset appeared during dashboard navigation (attempt ${attempt}/2).`);
    await configureStartScreenToContrabass(page);
  }

  throw new Error('[Auth] 시작 화면을 저장한 후에도 CONTRABASS 대시보드에 진입하지 못했습니다.');
}

/** 저장된 인증 상태로 CONTRABASS 대시보드에 진입한다. */
export async function openStoredContrabassSession(
  page: Page,
  options: LoginOptions = {},
): Promise<void> {
  await openContrabassDashboard(
    page,
    options.allowStartScreenReset ?? false,
    true,
  );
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
      `[Auth] TEST_PROVIDER_NAME=${JSON.stringify(TEST_ENV.providerName)}과 일치하는 CONTRABASS 공급자가 없습니다. 선택 가능: ${options.map(option => option.label).join(', ')}`,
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

/** ID / 비밀번호 / OTP 로그인 */
export async function performLogin(page: Page, options: LoginOptions = {}): Promise<void> {
  const allowStartScreenReset = options.allowStartScreenReset ?? false;
  console.log('[Auth] Connecting to login page...');
  try {
    await page.goto(TEST_ENV.loginUrl, { waitUntil: 'load' });
  } catch (error) {
    const redirectedFromLogin = !new URL(page.url()).pathname.includes('/login');
    if (!(error instanceof Error && error.message.includes('net::ERR_ABORTED') && redirectedFromLogin)) {
      throw error;
    }
    console.log('[Auth] Login navigation was replaced by an authenticated redirect:', page.url());
  }
  // 이미 인증된 세션은 현재 시작 화면을 거치지 않고 즉시 CONTRABASS 진입을 시도한다.
  // 시작 화면 재설정 필요 여부는 openContrabassDashboard에서 확인한다.
  const currentUrl = page.url();
  if (!currentUrl.includes('/login') || await page.locator(AUTHENTICATED_UI_SELECTOR).first().isVisible().catch(() => false)) {
    console.log('[Auth] Already authenticated on page:', currentUrl);
    await openContrabassDashboard(page, allowStartScreenReset);
    return;
  }

  await selectLanguage(page, '한국어');
  await page.waitForSelector('input[name="username"]', { timeout: 15000 });
  await page.fill('input[name="username"]', TEST_ENV.username);
  await page.fill('input[name="password"]', TEST_ENV.password);

  console.log('[Auth] Submitting credentials...');
  await page.click('button:has-text("Login"), button:has-text("로그인"), button[type="submit"]');

  const otpInput = page.locator(OTP_INPUT_SELECTOR).first();
  const passwordChangeText = page.getByText('비밀번호 변경', { exact: true }).first();
  const mandatoryResetModal = getStartScreenResetDialog(page);

  await Promise.race([
    otpInput.waitFor({ state: 'visible', timeout: 15000 }),
    passwordChangeText.waitFor({ state: 'visible', timeout: 15000 }),
    mandatoryResetModal.waitFor({ state: 'visible', timeout: 15000 }),
    page.waitForURL(url => !url.pathname.includes('/login'), { timeout: 15000 }),
  ]).catch(() => {});

  if (await passwordChangeText.isVisible().catch(() => false)) {
    console.log('[Auth] Password change modal — clicking Cancel...');
    await page.locator('button:has-text("취소")').first().click();
    await expect(otpInput).toBeVisible({ timeout: 10000 });
  }

  if (await otpInput.isVisible().catch(() => false)) {
    console.log('[Auth] Submitting OTP...');
    await otpInput.fill(TEST_ENV.otpCode);
    await otpInput.press('Enter');
    await page.waitForTimeout(3000);
  } else if (
    await mandatoryResetModal.isVisible().catch(() => false)
    || !new URL(page.url()).pathname.includes('/login')
  ) {
    console.log('[Auth] OTP was not requested; continuing with the authenticated page.');
  } else {
    throw new Error('[Auth] 로그인 후 OTP 또는 시작 화면 재설정 화면으로 전환되지 않았습니다.');
  }

  // 로그인 완료 직후 시작 화면 설정 검사 및 CONTRABASS 변경
  if (await mandatoryResetModal.isVisible().catch(() => false)) {
    if (!allowStartScreenReset) throw new Error(START_SCREEN_PREREQUISITE_ERROR);
    await configureStartScreenToContrabass(page);
  }

  // Contrabass 대시보드로 이동 보장
  await openContrabassDashboard(page, allowStartScreenReset);
  console.log('[Auth] Logged into CONTRABASS successfully.');
}

/**
 * 로그인 직후 필수 재설정 모달에서 CONTRABASS - 전체 프로젝트로 설정 및 저장
 */
export async function configureStartScreenToContrabass(page: Page): Promise<void> {
  const resetModal = getStartScreenResetDialog(page);

  // 로그인 직후 강제 재설정 모달이 늦게 나타나는 경우를 기다린다.
  await resetModal.waitFor({ state: 'visible', timeout: 10000 }).catch(() => {});

  if (!await resetModal.isVisible().catch(() => false)) {
    console.log('[Auth] 필수 시작 화면 재설정 모달이 없습니다. 기존 설정을 유지합니다.');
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
  console.log(`[Auth] Selected provider: ${selectedProvider.label}`);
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
  console.log(`[Auth] ${selectedProvider.label}의 전체 프로젝트를 CONTRABASS 시작 화면으로 저장했습니다.`);
}
