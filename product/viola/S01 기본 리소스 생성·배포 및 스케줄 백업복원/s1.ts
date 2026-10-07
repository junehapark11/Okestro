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

/** SeaweedFS Filer 접속 정보 (.env). */
export function getBackupRepoConfig() {
  const url = process.env.BACKUP_REPO_URL?.trim();
  const username = process.env.BACKUP_REPO_ID;
  const password = process.env.BACKUP_REPO_PW;
  const clusterName = getClusterName();

  if (!url) {
    throw new Error('.env 파일에 BACKUP_REPO_URL 값을 설정해주세요');
  }

  return {
    url: url.replace(/\/+$/, ''),
    username,
    password,
    clusterName,
  };
}

/** 기존 MinIO에서 사용하던 라이선스 확인 처리. 호출부 호환성을 위해 유지합니다. */
export async function dismissBackupRepoLicense(
  backupRepoPage: Page,
) {
  const acknowledge = backupRepoPage.getByRole('button', {
    name: 'Acknowledge',
    exact: true,
  });

  if (await acknowledge.isVisible()) {
    await acknowledge.click();
    await expect(acknowledge).toBeHidden({ timeout: UI_TIMEOUT });
  }
}

/** SeaweedFS Filer를 별도 탭에서 열고 루트 디렉터리를 확인합니다. */
export async function openBackupRepoWeb(page: Page) {
  const { url } = getBackupRepoConfig();
  const backupRepoPage = await page.context().newPage();

  try {
    await backupRepoPage.goto(`${url}/`, {
      waitUntil: 'domcontentloaded',
      timeout: UI_TIMEOUT,
    });

    await expect(
      backupRepoPage,
      'SeaweedFS Filer 웹 화면을 열지 못했습니다',
    ).toHaveTitle(/SeaweedFS Filer/i, { timeout: UI_TIMEOUT });

    await expect(
      backupRepoPage.getByRole('link', { name: 'buckets', exact: true }),
      'SeaweedFS 루트에서 buckets 폴더를 찾지 못했습니다',
    ).toBeVisible({ timeout: UI_TIMEOUT });

    return backupRepoPage;
  } catch (error) {
    await backupRepoPage.close();
    throw error;
  }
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

/** Filer 루트 → buckets → CLUSTER_NAME 폴더로 이동합니다. */
export async function openBackupRepoBucket(
  backupRepoPage: Page,
  clusterName: string = getClusterName(),
) {
  const { url } = getBackupRepoConfig();

  // 이전에 backups/restores 안에 들어가 있더라도 동일하게 동작합니다.
  await backupRepoPage.goto(`${url}/`, {
    waitUntil: 'domcontentloaded',
    timeout: UI_TIMEOUT,
  });

  const buckets = backupRepoPage.getByRole('link', {
    name: 'buckets',
    exact: true,
  });
  await expect(buckets, 'buckets 폴더를 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await buckets.click();
  await backupRepoPage.waitForURL(
    current => current.pathname.replace(/\/+$/, '') === '/buckets',
    { timeout: UI_TIMEOUT },
  );

  const cluster = backupRepoPage.getByRole('link', {
    name: clusterName,
    exact: true,
  });
  await expect(
    cluster,
    `buckets 아래에서 클러스터 폴더 "${clusterName}"을 찾지 못했습니다`,
  ).toBeVisible({ timeout: UI_TIMEOUT });
  await cluster.click();
  await backupRepoPage.waitForURL(
    current => current.pathname.replace(/\/+$/, '') ===
      `/buckets/${encodeURIComponent(clusterName)}`,
    { timeout: UI_TIMEOUT },
  );
}

/** CLUSTER_NAME 폴더에서 backups 또는 restores를 클릭합니다. */
export async function openBackupRepoFolder(
  backupRepoPage: Page,
  clusterName: string ,
  folderName: string,
) {
  const expectedParent = `/buckets/${encodeURIComponent(clusterName)}`;
  const actualParent = new URL(backupRepoPage.url()).pathname.replace(/\/+$/, '');

  if (actualParent !== expectedParent) {
    throw new Error(
      `폴더 이동 전 경로가 올바르지 않습니다: ${actualParent} (예상: ${expectedParent})`,
    );
  }

  const folder = backupRepoPage.getByRole('link', {
    name: folderName,
    exact: true,
  });
  await expect(
    folder,
    `클러스터 "${clusterName}"에서 "${folderName}" 폴더를 찾지 못했습니다`,
  ).toBeVisible({ timeout: UI_TIMEOUT });

  await folder.click();
  await backupRepoPage.waitForURL(
    current => current.pathname.replace(/\/+$/, '') ===
      `${expectedParent}/${encodeURIComponent(folderName)}`,
    { timeout: UI_TIMEOUT },
  );
}

/** 현재 클러스터 디렉터리로 복귀합니다 (브라우저 히스토리 무관). */
export async function returnToBackupRepoCluster(
  backupRepoPage: Page,
  clusterName: string = getClusterName(),
) {
  const { url } = getBackupRepoConfig();
  const path = `/buckets/${encodeURIComponent(clusterName)}`;
  await backupRepoPage.goto(`${url}${path}/`, {
    waitUntil: 'domcontentloaded',
    timeout: UI_TIMEOUT,
  });
  await backupRepoPage.waitForURL(
    current => current.pathname.replace(/\/+$/, '') === path,
    { timeout: UI_TIMEOUT },
  );
}
