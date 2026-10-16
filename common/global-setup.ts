import {
  chromium,
  type FullConfig,
} from '@playwright/test';
import {
  mkdir,
} from 'node:fs/promises';
import {
  dirname,
  resolve,
} from 'node:path';

import {
  loginWithCredentials,
  waitForLoggedInMenu,
} from './login/login';

export const AUTH_STATE_PATH = resolve(
  '.playwright',
  'auth',
  'user.json',
);

export default async function globalSetup(
  config: FullConfig,
) {
  if (process.env.PW_SKIP_GLOBAL_AUTH === '1') {
    console.log('[global-setup] 인증 설정을 건너뜁니다.');
    return;
  }

  if (process.env.PW_AUTH_PRODUCT === 'contrabass') {
    return;
  }

  const project = config.projects[0];
  const browser = await chromium.launch(
    project.use.launchOptions,
  );

  try {
    const context = await browser.newContext({
      baseURL: project.use.baseURL,
      ignoreHTTPSErrors: true,
      viewport: project.use.viewport,
      locale: project.use.locale,
    });
    const page = await context.newPage();

    await loginWithCredentials(page);
    await waitForLoggedInMenu(page);

    const authStatePath = AUTH_STATE_PATH;
    await mkdir(dirname(authStatePath), {
      recursive: true,
    });
    await context.storageState({
      path: authStatePath,
    });
  } finally {
    await browser.close();
  }
}
