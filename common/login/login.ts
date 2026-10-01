import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  selectLanguage,
} from '../utils/actions';

const LOGIN_RESULT_TIMEOUT = 30_000;

const OTP_INPUT_SELECTOR = [
  'input[placeholder*="verification code"]',
  'input[placeholder*="인증"]',
  'input[placeholder*="otp"]',
  'input[placeholder*="OTP"]',
].join(', ');

function otpInputLocator(page: Page): Locator {
  return page
    .getByRole('textbox', {
      name: /인증 코드를 입력해 주세요|verification code/i,
    })
    .or(page.locator(OTP_INPUT_SELECTOR))
    .first();
}

function startScreenResetDialog(page: Page): Locator {
  return page
    .getByRole('dialog')
    .filter({
      hasText: /시작 화면 재설정|시작화면 재설정/,
    })
    .first();
}

function loginCredentials(): { username: string; password: string; emailCode: string } {
  const username = process.env.USERNAME;
  const password = process.env.PASSWORD;
  const missing = [
    !username && 'USERNAME',
    !password && 'PASSWORD',
  ].filter(Boolean);

  if (missing.length > 0) {
    throw new Error(
      `.env 파일에 다음 값을 설정해주세요: ${missing.join(', ')}`,
    );
  }

  return {
    username: username as string,
    password: password as string,
    emailCode: process.env.BF_EMAIL_CODE || '123456',
  };
}

async function openLoginPage(page: Page): Promise<void> {
  try {
    await page.goto('/login', { waitUntil: 'load' });
  } catch (error) {
    const redirectedFromLogin = !new URL(page.url()).pathname.includes('/login');
    if (!(error instanceof Error && error.message.includes('net::ERR_ABORTED') && redirectedFromLogin)) {
      throw error;
    }
  }
}

/** Viola와 Contrabass가 같이 쓰는 아이디, 비밀번호, OTP 로그인. */
export async function loginWithCredentials(page: Page): Promise<void> {
  const { username, password, emailCode } = loginCredentials();
  await openLoginPage(page);
  if (!new URL(page.url()).pathname.includes('/login')) return;

  await selectLanguage(page, '한국어');

  const usernameInput = page
    .getByRole('textbox', { name: '아이디를 입력해 주세요' })
    .or(page.locator('input[name="username"]'))
    .first();
  const passwordInput = page
    .getByRole('textbox', { name: '비밀번호를 입력해 주세요' })
    .or(page.locator('input[name="password"]'))
    .first();
  await expect(usernameInput).toBeVisible({ timeout: 15_000 });
  await expect(passwordInput).toBeVisible();
  await usernameInput.fill(username);
  await passwordInput.fill(password);

  const loginButton = page.getByRole('button', { name: '로그인', exact: true });
  if (await loginButton.isVisible().catch(() => false)) {
    await loginButton.click();
  } else {
    await page.locator('button:has-text("Login"), button[type="submit"]').first().click();
  }

  const otpInput = otpInputLocator(page);
  const passwordChangeText = page.getByText('비밀번호 변경', { exact: true }).first();
  const resetModal = startScreenResetDialog(page);

  await Promise.race([
    otpInput.waitFor({ state: 'visible', timeout: LOGIN_RESULT_TIMEOUT }),
    passwordChangeText.waitFor({ state: 'visible', timeout: LOGIN_RESULT_TIMEOUT }),
    resetModal.waitFor({ state: 'visible', timeout: LOGIN_RESULT_TIMEOUT }),
    page.waitForURL(url => !url.pathname.includes('/login'), { timeout: LOGIN_RESULT_TIMEOUT }),
  ]).catch(() => undefined);

  if (await passwordChangeText.isVisible().catch(() => false)) {
    await page.locator('button:has-text("취소")').first().click();
    await expect(otpInput).toBeVisible({ timeout: 10_000 });
  }

  if (await resetModal.isVisible().catch(() => false)) return;

  if (await otpInput.isVisible().catch(() => false)) {
    await otpInput.fill(emailCode);
    await otpInput.press('Enter').catch(() => undefined);
    await Promise.race([
      page.waitForURL(url => !url.pathname.includes('/login'), { timeout: LOGIN_RESULT_TIMEOUT }),
      resetModal.waitFor({ state: 'visible', timeout: LOGIN_RESULT_TIMEOUT }),
    ]).catch(() => undefined);
    return;
  }

  if (!new URL(page.url()).pathname.includes('/login')) return;

  const notice = page.locator('.ant-message-notice, .ant-alert, [role="alert"]').first();
  const noticeText = (await notice.innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
  const detail = noticeText ? ` 화면 메시지: ${noticeText}` : ` 현재 주소: ${page.url()}`;
  throw new Error(`[Auth] 로그인 후 OTP 또는 시작 화면 재설정 화면으로 전환되지 않았습니다.${detail}`);
}

/** Viola 로그인 완료 확인. 첫 메뉴가 보일 때까지 기다린다. */
export async function waitForLoggedInMenu(page: Page): Promise<void> {
  await expect(page.getByRole('menuitem').first()).toBeVisible({
    timeout: LOGIN_RESULT_TIMEOUT,
  });
}
