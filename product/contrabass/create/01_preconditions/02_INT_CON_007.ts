import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  clickListCreate,
  fillPlaceholder,
  findTableRow,
  openContrabassList,
  submitCreateForm,
  switchProject,
  waitForCreateSurface,
} from '../../utils';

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
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  await switchProject(page, targetProject);
  await openContrabassList(page, '/contrabass/storage/volume-type', targetProject);
  await clickListCreate(page);
  const modal = await waitForCreateSurface(page, /볼륨 타입 생성|Create Volume Type/);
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
  const selectedBackend = availableOptions[selectedIndex];
  await options.nth(selectedIndex).click();

  await submitCreateForm(
    page,
    modal,
    (url, method) => method === 'POST' && /\/block-storage\/volumes\/volume-type(?:\?|$)/.test(url),
    '볼륨 타입 생성',
  );
  await openContrabassList(page, '/contrabass/storage/volume-type', targetProject);
  const tableRow = await findTableRow(page, volumeTypeName);
  await expect(tableRow).toContainText(selectedBackend);
  saveIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME, volumeTypeName);
  saveIdsEnv(IDS_KEYS.QA_VOLUME_TYPE_NAME, volumeTypeName);
  await captureStep(page, testInfo, 'INT_CON_007-success');
}
