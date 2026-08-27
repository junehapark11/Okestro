import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  getNamespace,
} from '../viola-common/utils';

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

function getClusterName() {
  const clusterName = process.env.CLUSTER_NAME;

  if (!clusterName) {
    throw new Error(
      '.env 파일에 CLUSTER_NAME 값을 설정해주세요',
    );
  }

  return clusterName;
}

async function fillYamlEditor(
  page: Page,
  yaml: string,
) {
  const editor = page.locator('.monaco-editor').first();

  await expect(editor).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const filled = await page.evaluate(value => {
    const monaco = (
      window as Window & {
        monaco?: {
          editor: {
            getEditors?: () => {
              getDomNode?: () => HTMLElement | null;
              getModel?: () => {
                setValue: (next: string) => void;
              } | null;
              setValue: (next: string) => void;
            }[];
            getModels: () => {
              setValue: (next: string) => void;
            }[];
          };
        };
      }
    ).monaco;

    const visible = monaco?.editor.getEditors?.().find(item => {
      const node = item.getDomNode?.();

      return Boolean(node?.offsetParent);
    });

    if (visible) {
      visible.getModel?.()?.setValue(value);
      visible.setValue(value);
      return true;
    }

    const model = monaco?.editor.getModels?.()[0];

    if (model) {
      model.setValue(value);
      return true;
    }

    return false;
  }, yaml);

  if (filled) {
    return;
  }

  await editor.click();

  const modifier = process.platform === 'darwin'
    ? 'Meta'
    : 'Control';

  await page.keyboard.press(`${modifier}+A`);
  await page.keyboard.press('Backspace');

  try {
    await page.context().grantPermissions([
      'clipboard-read',
      'clipboard-write',
    ]);
  } catch {
    /*
     * 권한 부여가 안 되면 아래 클립보드 붙여넣기를 시도합니다.
     */
  }

  await page.evaluate(async text => {
    await navigator.clipboard.writeText(text);
  }, yaml);
  await page.keyboard.press(`${modifier}+V`);
}

async function selectCluster(
  page: Page,
  clusterName: string,
) {
  const clusterSelect = page
    .getByText('클러스터', {
      exact: true,
    })
    .last()
    .locator(
      'xpath=following::div[contains(@class,"ant-form-item-control")][1]',
    )
    .locator('.ant-select')
    .first();

  await expect(
    clusterSelect,
    '클러스터 선택 상자를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const selected = clusterSelect
    .locator('.ant-select-selection-item')
    .first();
  const current = (
    (await selected.textContent()) ?? ''
  ).trim();

  if (current === clusterName) {
    return;
  }

  await clusterSelect
    .locator('.ant-select-selector')
    .click({
      force: true,
    });

  const dropdown = page.locator(
    '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
  ).last();

  await expect(
    dropdown,
    '클러스터 드롭다운이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const option = dropdown
    .locator('.ant-select-item-option')
    .filter({
      hasText: new RegExp(
        `^${clusterName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`,
      ),
    })
    .first();

  await expect(
    option,
    `클러스터 "${clusterName}" 옵션을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  await expect(
    dropdown,
    '클러스터 드롭다운이 닫히지 않았습니다',
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  await expect(selected).toHaveText(clusterName, {
    timeout: UI_TIMEOUT,
  });
}

/* 목록의 생성 버튼부터 고급 모드 YAML로 ResourceQuota를 만듭니다. */
export async function createResourceQuota(
  page: Page,
  options?: {
    name?: string;
    namespace?: string;
    clusterName?: string;
    pods?: string;
  },
) {
  const name = options?.name ?? 'bqa-s1-quota';
  const namespace =
    options?.namespace ?? getNamespace();
  const clusterName =
    options?.clusterName ?? getClusterName();
  const pods = options?.pods ?? '4';

  const listCreate = page
    .getByRole('button', {
      name: /생성/,
    })
    .filter({
      hasText: '생성',
    })
    .first();

  await expect(listCreate).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await listCreate.click();

  await expect(
    page.getByText('리소스 쿼터 생성').last(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const advancedMode = page
    .getByText('고급 모드', {
      exact: true,
    })
    .first();

  await expect(advancedMode).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await advancedMode.click();

  await expect(
    page.locator('.monaco-editor').first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await selectCluster(page, clusterName);

  const yaml = [
    'apiVersion: v1',
    'kind: ResourceQuota',
    'metadata:',
    `  name: ${name}`,
    `  namespace: ${namespace}`,
    'spec:',
    '  hard:',
    `    pods: "${pods}"`,
  ].join('\n');

  await fillYamlEditor(page, yaml);

  const validate = page.getByRole(
    'button',
    {
      name: 'YAML 유효성 검사',
      exact: true,
    },
  );

  await expect(validate).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await validate.click();

  await expect(
    page.getByText(
      /The requested YAML can be created|생성할 수 있습니다/,
    ),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const footerCreate = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '생성',
      exact: true,
    });

  await expect(footerCreate).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await footerCreate.click();

  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: '알림',
    })
    .last();

  await expect(confirmDialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const confirmCreate = confirmDialog.getByRole(
    'button',
    {
      name: '확인',
      exact: true,
    },
  );

  await expect(confirmCreate).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirmCreate.click();

  await expect(confirmDialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });

  await expect(
    page.getByText('리소스 쿼터 생성', {
      exact: true,
    }).last(),
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });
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
