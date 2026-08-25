import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

export function getMinioConfig() {
  const url =
    process.env.MINIO_URL
    ?? process.env.MINION_URL;
  const username = process.env.MINIO_ID;
  const password = process.env.MINIO_PW;
  const clusterName = process.env.CLUSTER_NAME;

  if (!url || !username || !password) {
    throw new Error(
      '.env 파일에 MINIO_URL(또는 MINION_URL), MINIO_ID, MINIO_PW 값을 설정해주세요',
    );
  }

  return {
    url,
    username,
    password,
    bucket:
      process.env.MINIO_BUCKET
      ?? clusterName,
  };
}

export async function dismissMinioLicense(
  minioPage: Page,
) {
  const acknowledge = minioPage.getByRole(
    'button',
    {
      name: 'Acknowledge',
      exact: true,
    },
  );

  const deadline = Date.now() + 3_000;

  while (Date.now() < deadline) {
    if (await acknowledge.isVisible()) {
      await acknowledge.click();
      await expect(acknowledge).toBeHidden({
        timeout: UI_TIMEOUT,
      });
      return;
    }

    await minioPage.waitForTimeout(200);
  }
}

export async function openMinioWeb(
  page: Page,
) {
  const {
    url,
    username,
    password,
  } = getMinioConfig();
  const minioPage = await page.context().newPage();

  await minioPage.goto(url, {
    waitUntil: 'domcontentloaded',
  });

  const accessKey = minioPage
    .locator('#accessKey')
    .or(minioPage.getByPlaceholder(/username|access/i))
    .first();
  const secretKey = minioPage
    .locator('#secretKey')
    .or(minioPage.getByPlaceholder(/password|secret/i))
    .first();

  const loginVisible = await accessKey
    .waitFor({
      state: 'visible',
      timeout: 5_000,
    })
    .then(() => true)
    .catch(() => false);

  if (loginVisible) {
    await accessKey.fill(username);
    await secretKey.fill(password);

    const loginButton = minioPage
      .getByRole('button', {
        name: /log ?in|로그인/i,
      })
      .or(minioPage.locator('button[type="submit"]'))
      .first();

    await loginButton.click();
  }

  await dismissMinioLicense(minioPage);

  await expect(
    minioPage.getByText(/create bucket|filter buckets/i).first(),
    'MinIO 웹 콘솔 로그인 후 버킷 목록을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  return minioPage;
}

export async function openMinioBucket(
  minioPage: Page,
) {
  const { bucket } = getMinioConfig();

  const bucketButton = minioPage.locator(
    `#manageBucket-${bucket}`,
  );

  await expect(
    bucketButton,
    `MinIO에서 버킷 "${bucket}"을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await bucketButton.click();
  await minioPage.waitForURL(
    new RegExp(`/browser/${bucket}(?:/)?$`),
    {
      timeout: UI_TIMEOUT,
    },
  );
}

export async function openMinioFolder(
  minioPage: Page,
  folderName: string,
) {
  const { bucket } = getMinioConfig();
  const folder = minioPage
    .getByRole('gridcell', {
      name: folderName,
      exact: true,
    })
    .first();

  await expect(
    folder,
    `MinIO에서 "${folderName}" 폴더를 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await folder.click();
  await minioPage.waitForURL(
    new RegExp(`/browser/${bucket}/${folderName}`),
    {
      timeout: UI_TIMEOUT,
    },
  );
}
