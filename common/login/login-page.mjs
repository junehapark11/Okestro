import { expect } from '@playwright/test';

/** `node run.mjs` · api-config 경로용. login-page.ts 와 동작·상수 동일 유지. */
export const LOGIN_UI_TIMEOUT = 30_000;
const LOGIN_PREPARE_ATTEMPTS = 3;

function isLoginPath(page) {
  return new URL(page.url()).pathname.includes('/login');
}

function languageSelector(page) {
  return page
    .getByRole('combobox', {
      name: /언어 변경|Language Change|言語/,
    })
    .or(page.getByRole('combobox'))
    .first();
}

async function waitForLoginShell(page) {
  await page.waitForLoadState('domcontentloaded').catch(() => undefined);
  await page.waitForLoadState('networkidle', { timeout: 15_000 }).catch(() => undefined);
}

/** /login 이동. 이미 로그인되어 리다이렉트된 경우는 그대로 둔다. */
export async function openLoginPage(page) {
  let lastError;
  for (let attempt = 1; attempt <= LOGIN_PREPARE_ATTEMPTS; attempt += 1) {
    try {
      await page.goto('/login', {
        waitUntil: 'load',
        timeout: LOGIN_UI_TIMEOUT,
      });
      await waitForLoginShell(page);
      return;
    } catch (error) {
      lastError = error;
      const redirectedFromLogin = !isLoginPath(page);
      if (
        error instanceof Error
        && error.message.includes('net::ERR_ABORTED')
        && redirectedFromLogin
      ) {
        return;
      }
      if (attempt >= LOGIN_PREPARE_ATTEMPTS) break;
      console.warn(
        `[Auth] 로그인 화면 이동 재시도 (${attempt + 1}/${LOGIN_PREPARE_ATTEMPTS})`,
      );
      await page.reload({ waitUntil: 'load', timeout: LOGIN_UI_TIMEOUT }).catch(() => undefined);
    }
  }
  throw lastError instanceof Error
    ? lastError
    : new Error('[Auth] 로그인 화면으로 이동하지 못했습니다.');
}

async function reloadLoginPage(page) {
  if (isLoginPath(page)) {
    await page.reload({ waitUntil: 'load', timeout: LOGIN_UI_TIMEOUT });
  } else {
    await page.goto('/login', { waitUntil: 'load', timeout: LOGIN_UI_TIMEOUT });
  }
  await waitForLoginShell(page);
}

/** 로그인 화면 combobox로 표시 언어를 맞춘다. UI가 비었을 때는 새로고침 후 재시도한다. */
export async function selectLanguage(page, language = '한국어') {
  if (!isLoginPath(page)) return;

  let lastError;
  for (let attempt = 1; attempt <= LOGIN_PREPARE_ATTEMPTS; attempt += 1) {
    const selector = languageSelector(page);
    try {
      await expect(selector).toBeVisible({
        timeout: LOGIN_UI_TIMEOUT,
      });
      const current = await selector.textContent();
      if (current?.includes(language)) return;

      await selector.click();
      await page
        .getByRole('option', { name: language, exact: true })
        .click();
      await expect(selector).toContainText(language, {
        timeout: LOGIN_UI_TIMEOUT,
      });
      return;
    } catch (error) {
      lastError = error;
      if (attempt >= LOGIN_PREPARE_ATTEMPTS) break;
      console.warn(
        `[Auth] 언어 변경 UI 재시도 (${attempt + 1}/${LOGIN_PREPARE_ATTEMPTS}) — 로그인 화면을 새로고침합니다.`,
      );
      await reloadLoginPage(page);
    }
  }

  throw lastError instanceof Error
    ? lastError
    : new Error('언어 변경 요소가 화면에 없습니다');
}

/** /login 진입 + 언어 선택 (Contrabass·Viola 공통). */
export async function prepareLoginScreen(page, language = '한국어') {
  await openLoginPage(page);
  if (!isLoginPath(page)) return;
  await selectLanguage(page, language);
}
