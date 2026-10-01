import {
  test,
  expect,
} from '@playwright/test';

import { loginWithCredentials, waitForLoggedInMenu } from './login';

test.use({
  ignoreHTTPSErrors: true,
  storageState: {
    cookies: [],
    origins: [],
  },
});

test(
  '공통 로그인 성공',
  async ({ page }) => {
    test.setTimeout(60_000);

    await loginWithCredentials(page);
    await waitForLoggedInMenu(page);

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
