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
  loginBootFactory,
} from '../product/bootfactory/login';

export const AUTH_STATE_PATH = resolve(
  '.playwright',
  'auth',
  'user.json',
);

export default async function globalSetup(
  config: FullConfig,
) {
  if (process.env.PW_SKIP_GLOBAL_AUTH === '1') {
    console.log(
      '[global-setup] Contrabass는 시나리오 브라우저에서 직접 로그인합니다.',
    );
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
    });
    const page = await context.newPage();

    await loginBootFactory(page);
    await mkdir(dirname(AUTH_STATE_PATH), {
      recursive: true,
    });
    await context.storageState({
      path: AUTH_STATE_PATH,
    });
  } finally {
    await browser.close();
  }
}
