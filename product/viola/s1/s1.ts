import {
  expect,
  type Page,
} from '@playwright/test';

import {
  noteCreatedResource,
} from '../../../common/logging/test-log';
import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  getNamespace,
  revealSelectOption,
} from '../viola-common/utils';

import {
  getYamlVar,
} from '../viola-common/yaml/yaml';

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

async function selectScheduleCluster(
  page: Page,
  clusterName: string,
) {
  const clusterLabel = page.getByText(/^클러스터\s*\*?$/).last();
  const clusterSelect = clusterLabel.locator(
    'xpath=following::*[contains(@class,"ant-select")][1]',
  );

  await expect(clusterSelect, '클러스터 선택 상자를 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await clusterSelect.scrollIntoViewIfNeeded();

  const current = (
    (await clusterSelect.locator('.ant-select-selection-item').first().textContent()) ?? ''
  ).trim();

  if (current === clusterName) {
    return;
  }

  await clusterSelect.locator('.ant-select-selector').click();

  const dropdown = page.locator(
    '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
  ).last();
  const option = dropdown.locator('.ant-select-item-option').filter({
    hasText: new RegExp(
      `^${clusterName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`,
    ),
  }).first();

  await revealSelectOption(dropdown, option);

  await expect(option, `클러스터 "${clusterName}" 옵션을 찾지 못했습니다`).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();
  await expect(clusterSelect.locator('.ant-select-selection-item').first()).toHaveText(
    clusterName,
    { timeout: UI_TIMEOUT },
  );
}

async function selectGeneralNamespace(
  page: Page,
  namespace: string,
) {
  const spinning = page.locator('.ant-spin-spinning');

  if (await spinning.count() > 0) {
    await expect(spinning.first()).toBeHidden({
      timeout: UI_TIMEOUT,
    });
  }

  const groupTitle = page.getByText(/^일반 네임스페이스/).last();

  await expect(groupTitle, '일반 네임스페이스 그룹을 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await groupTitle.scrollIntoViewIfNeeded();

  let namespaceText = page.getByText(namespace, { exact: true }).last();

  if (!await namespaceText.isVisible()) {
    await groupTitle.click();
    namespaceText = page.getByText(namespace, { exact: true }).last();
  }

  await expect(
    namespaceText,
    `일반 네임스페이스에서 "${namespace}"를 찾지 못했습니다`,
  ).toBeVisible({ timeout: UI_TIMEOUT });
  await namespaceText.scrollIntoViewIfNeeded();

  const row = namespaceText.locator(
    'xpath=ancestor::*[contains(@class,"treenode") or contains(@class,"checkbox-wrapper") or self::label][1]',
  );
  const checkbox = row.locator('.ant-tree-checkbox, .ant-checkbox').first();

  if (!await checkbox.evaluate(element => /checked/.test(element.className))) {
    await checkbox.click();
  }

  await expect(checkbox).toHaveClass(/checked/, {
    timeout: UI_TIMEOUT,
  });
}

/** 스케줄 탭에서 백업 스케줄을 만듭니다. 이름은 bqa-s1-yymmddhhmmss 입니다. */
export async function createScheduleBackup(page: Page) {
  const clusterName = getClusterName();
  const namespace = getNamespace();
  const scheduleName = getYamlVar('s01', 'SCHEDULE_NAME');

  await expect(
    page.getByText('스케줄 규칙', { exact: true }).first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const create = page
    .locator('button')
    .filter({
      hasText: '생성',
      visible: true,
    })
    .last();

  await expect(create, '스케줄 생성 버튼을 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await create.scrollIntoViewIfNeeded();
  await create.click();

  await expect(page.getByText('백업 스케줄 생성').first()).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const namespaceBackup = page.getByRole('radio', {
    name: '네임스페이스 백업',
    exact: true,
  }).first();

  await namespaceBackup.locator('xpath=ancestor::label[1]').click();

  await selectScheduleCluster(page, clusterName);
  await selectGeneralNamespace(page, namespace);

  const nameItem = page.locator('.ant-form-item').filter({
    has: page.getByRole('button', {
      name: '중복확인',
      exact: true,
    }),
  }).first();
  const nameInput = nameItem.locator('input').first();

  await nameInput.fill(scheduleName);
  await nameItem.getByRole('button', {
    name: '중복확인',
    exact: true,
  }).click();
  await expect(page.getByText(/사용 가능|사용할 수 있|중복되지/)).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const minute = (new Date().getMinutes() + 5) % 60;
  const minuteInput = page.getByPlaceholder(/^분을 입력/).last();

  await expect(minuteInput, '분 선택 입력을 찾지 못했습니다').toBeAttached({
    timeout: UI_TIMEOUT,
  });
  await minuteInput.evaluate((element) => {
    const panel = element.closest('.panel-body');

    if (!(panel instanceof HTMLElement)) {
      element.scrollIntoView({
        block: 'center',
        inline: 'nearest',
      });
      return;
    }

    const elementBox = element.getBoundingClientRect();
    const panelBox = panel.getBoundingClientRect();
    panel.scrollTop += elementBox.top - panelBox.top - panel.clientHeight / 3;
  });
  await minuteInput.fill(String(minute));
  await expect(minuteInput).toHaveValue(String(minute));

  const next = page.getByRole('button', {
    name: '다음',
    exact: true,
  });

  await next.scrollIntoViewIfNeeded();
  await next.click();

  await expect(page.getByText('백업 후크 설정').first()).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await page.getByRole('button', {
    name: '생성',
    exact: true,
  }).click();

  const createNotice = page.getByRole('dialog').filter({
    hasText: '생성하시겠습니까',
  }).last();

  await expect(createNotice, '스케줄 생성 알림을 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await createNotice.getByRole('button', {
    name: '확인',
    exact: true,
  }).click();
  await expect(createNotice).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  await expect(page.getByRole('button', {
    name: '이전',
    exact: true,
  })).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  noteCreatedResource('Schedule', scheduleName);

  return scheduleName;
}

/** 백업 파일 행의 오른쪽 메뉴에서 복원을 실행합니다. */
export async function restoreBackupFile(
  page: Page,
  backupName: string,
) {
  const row = page
    .locator('tbody.ant-table-tbody tr.ant-table-row')
    .filter({
      hasText: backupName,
      visible: true,
    })
    .first();

  await expect(row).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const trigger = row
    .locator('td')
    .last()
    .locator('button, .ant-dropdown-trigger')
    .first();

  await expect(trigger).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await trigger.click();

  const restore = page
    .locator('.ant-dropdown:not(.ant-dropdown-hidden)')
    .locator('button, [role="menuitem"]')
    .filter({
      hasText: '복원',
      visible: true,
    })
    .first();

  await expect(restore, '백업 행 메뉴에서 복원 버튼을 찾지 못했습니다').toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await restore.click();

  const dialog = page.getByRole('dialog').last();

  await expect(dialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const acknowledged = dialog
    .locator('label.ant-checkbox-wrapper')
    .filter({
      hasText: '확인했습니다',
    });

  if (await acknowledged.count() > 0) {
    await acknowledged.first().click();
  }

  const confirm = dialog
    .getByRole('button', { name: /복원|확인/ })
    .filter({ visible: true })
    .last();

  await expect(confirm).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirm.click();
  await expect(dialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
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
