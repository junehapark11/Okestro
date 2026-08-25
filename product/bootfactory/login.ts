import {
  expect,
  type Page,
} from '@playwright/test';

import {
  selectLanguage,
} from '../../common/utils/actions';

export async function loginBootFactory(
  page: Page,
) {
  const username = process.env.USERNAME;
  const password = process.env.PASSWORD;
  const emailCode = process.env.BF_EMAIL_CODE;

  const missingVariables = [
    !username && 'USERNAME',
    !password && 'PASSWORD',
  ].filter(Boolean);

  if (missingVariables.length > 0) {
    throw new Error(
      `.env 파일에 다음 값을 설정해주세요: ${missingVariables.join(', ')}`,
    );
  }

  /*
   * 1. 로그인 페이지 접속
   */
  await page.goto('/login');

  await expect(page).toHaveTitle(
    /OKESTRO/i,
  );

  /*
   * 2. 한국어로 변경
   */
  await selectLanguage(page, '한국어');

  /*
   * 3. 로그인 정보 입력
   */
  const usernameInput = page.getByRole(
    'textbox',
    {
      name: '아이디를 입력해 주세요',
    },
  );

  const passwordInput = page.getByRole(
    'textbox',
    {
      name: '비밀번호를 입력해 주세요',
    },
  );

  await expect(usernameInput).toBeVisible();
  await expect(passwordInput).toBeVisible();

  await usernameInput.fill(username!);
  await passwordInput.fill(password!);

  /*
   * 4. 로그인 버튼 클릭
   */
  await page
    .getByRole('button', {
      name: '로그인',
      exact: true,
    })
    .click();

  /*
   * 5. 이메일 인증이 있는 사이트만 코드를 입력합니다.
   */
  const verificationInput = page.getByRole(
    'textbox',
    {
      name: '인증 코드를 입력해 주세요',
    },
  );

  const verificationWait = verificationInput
    .waitFor({
      state: 'visible',
      timeout: 30_000,
    })
    .then(() => 'code' as const);

  const loginWait = page
    .waitForURL(
      url => !url.pathname.includes('/login'),
      {
        timeout: 30_000,
      },
    )
    .then(() => 'done' as const);

  const outcome = await Promise.race([
    verificationWait,
    loginWait,
  ]);

  if (outcome === 'done') {
    void verificationWait.catch(() => undefined);
  } else {
    if (!emailCode) {
      throw new Error(
        '이메일 인증이 필요합니다. .env 파일에 BF_EMAIL_CODE를 설정해주세요',
      );
    }

    await verificationInput.fill(emailCode);

    /*
     * 별도의 인증 확인 버튼이 있다면 추가
     */
    // await page
    //   .getByRole('button', {
    //     name: '확인',
    //     exact: true,
    //   })
    //   .click();

    await loginWait;
  }

  /*
   * 로그인 완료 후 메뉴가 나타날 때까지 대기
   */
  const firstMenuItem = page
  .getByRole('menuitem')
  .first();
  
  await expect(firstMenuItem).toBeVisible({
  timeout: 30_000,
  });
}