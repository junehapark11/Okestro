import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import {
  clickListCreate,
  fillPlaceholder,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

async function storageBackendOptions(page: Page): Promise<Locator> {
  const roleOptions = page.getByRole('option');
  if (await roleOptions.first().isVisible().catch(() => false)) return roleOptions;
  return page.locator('.ant-select-dropdown:visible .ant-select-item-option:not(.ant-select-item-option-disabled)');
}

export async function createVolumeType(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const volumeTypeName = generateResourceName('vt');
  const targetProject = TEST_ENV.projectName;
  await step(1, 3, '볼륨 타입 메뉴 진입', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.volumeType, targetProject);
    await clickListCreate(page);
  });
  let modal = page.locator('body');
  let selectedBackend = '';
  await step(2, 3, '볼륨 타입 생성 폼 입력', async () => {
  modal = await waitForCreateSurface(page, /볼륨 타입 생성|Create Volume Type/);
  await fillPlaceholder(modal, /이름/, volumeTypeName);
  const desc = modal.getByPlaceholder(/설명/).first();
  if (await desc.isVisible().catch(() => false)) {
    await desc.fill('QA Volume Type Multiattach Support');
  }

  const namedCombobox = modal.getByRole('combobox', {
    name: /스토리지 백엔드|Storage Backend/i,
  }).first();
  const backendItem = modal.locator('.ant-form-item, .form-item')
    .filter({ hasText: /스토리지 백엔드|Storage Backend/i })
    .first();
  const fallbackCombobox = backendItem
    .getByRole('combobox')
    .or(backendItem.locator('.ant-select-selector'))
    .first();
  const combobox = await namedCombobox.isVisible().catch(() => false)
    ? namedCombobox
    : fallbackCombobox;
  await combobox.click();

  const options = await storageBackendOptions(page);
  await expect(options.first()).toBeVisible({ timeout: 10_000 });
  const requested = TEST_ENV.storageBackendName?.replace(/\s+/g, ' ').trim().toLocaleLowerCase();
  const availableOptions = (await options.allInnerTexts())
    .map(option => option.trim());
  const normalizedOptions = availableOptions
    .map(option => option.replace(/\s+/g, ' ').toLocaleLowerCase());
  let selectedIndex = 0;
  if (requested) {
    selectedIndex = normalizedOptions.findIndex(option => option === requested);
    if (selectedIndex === -1) {
      selectedIndex = normalizedOptions.findIndex(option => option.includes(requested));
    }
    if (selectedIndex === -1) {
      throw new Error(
        `요청한 스토리지 백엔드 "${TEST_ENV.storageBackendName}"과 일치하는 옵션이 없습니다. 선택 가능: ${availableOptions.join(', ')}`,
      );
    }
  }
  selectedBackend = availableOptions[selectedIndex];
  await options.nth(selectedIndex).click();
  detail({ name: volumeTypeName, project: targetProject, backend: selectedBackend });
  });

  await step(3, 3, '볼륨 타입 생성 확인', async () => {
  await submitCreateForm(
    page,
    modal,
    (url, method) => method === 'POST' && /\/block-storage\/volumes\/volume-type(?:\?|$)/.test(url),
    '볼륨 타입 생성',
  );
  const tableRow = await findTableRow(page, volumeTypeName);
  await expect(tableRow).toContainText(selectedBackend);
  saveIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME, volumeTypeName);
  createdResource(IDS_KEYS.VOLUME_TYPE_NAME, volumeTypeName);
  await captureStep(page, testInfo, 'INT-CON-007-success');
  });
}
