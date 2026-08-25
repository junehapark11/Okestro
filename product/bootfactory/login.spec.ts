import {
  test,
  expect,
} from '@playwright/test';

import { loginBootFactory } from './login';

test.use({
  ignoreHTTPSErrors: true,
  storageState: {
    cookies: [],
    origins: [],
  },
});

test(
  'BootFactory 한국어 로그인 성공',
  async ({ page }) => {
    test.setTimeout(60_000);

    await loginBootFactory(page);

    /*
     * 로그인 완료 검증
     */
    await expect(page).not.toHaveURL(
      /\/login/i,
    );

    await expect(
      page
        .locator('main')
        .filter({ visible: true })
        .first(),
    ).toBeVisible();
  },
);