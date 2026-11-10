import {
  expect,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import { CinderPage } from '../../support/cinder';
import {
  clickListCreate,
  fillPlaceholder,
  selectByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

async function assignAdminRoleToAllUsers(page: Page, targetProject: string): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.project, targetProject);
  const projectRow = await findTableRow(page, targetProject);
  await openRowAction(page, projectRow, /멤버 관리|Manage Members/);
  const modal = page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const leftList = modal.locator('.listbox-list-body, .list-body').first();
  const middleList = modal.locator('.listbox-list-body, .list-body').nth(1);
  const users = (await leftList.innerText().catch(() => ''))
    .split('\n')
    .map(name => name.trim())
    .filter(name => name.length > 0 && name !== '사용자 전체');
  for (const user of users) {
    await leftList.getByText(user, { exact: true }).first().click();
    const semanticCheckbox = middleList.getByRole('checkbox', { name: /admin/i }).first();
    if (await semanticCheckbox.isVisible().catch(() => false)) {
      if (!await semanticCheckbox.isChecked()) await semanticCheckbox.check();
      await expect(semanticCheckbox).toBeChecked();
      continue;
    }

    const adminRole = middleList.getByText(/^admin$/).first();
    const legacyCheckbox = adminRole
      .locator('xpath=ancestor::*[.//input[@type="checkbox"] or contains(@class,"ant-checkbox")][1]');
    const checked = await legacyCheckbox
      .locator('.ant-checkbox-checked, input:checked')
      .count();
    if (!checked) await adminRole.click();
    await expect.poll(async () => (
      legacyCheckbox.locator('.ant-checkbox-checked, input:checked').count()
    ), {
      timeout: 5_000,
      message: `${user} 사용자의 admin 역할이 선택되지 않았습니다.`,
    }).toBeGreaterThan(0);
  }
  await modal.getByRole('button', { name: /확인|Confirm/ }).click();
  await expect(modal).toBeHidden({ timeout: 15_000 });
}

export async function createVolumeGroupResources(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = TEST_ENV.projectName;
  const volumeTypeName = requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  await step(1, 4, '프로젝트 멤버 admin 역할 부여', async () => {
    await assignAdminRoleToAllUsers(page, targetProject);
    detail({ project: targetProject });
  });

  const targetVgtName = generateResourceName('vgt');
  await step(2, 4, '볼륨 그룹 타입 생성', async () => {
  await openContrabassMenuList(page, CONTRABASS_MENU.volumeGroupType, targetProject);
  await clickListCreate(page);
  const typeForm = await waitForCreateSurface(page, /볼륨 그룹 타입 생성|Create Volume Group Type/);
  await fillPlaceholder(typeForm, /이름/, targetVgtName);
  const typeDesc = typeForm.getByPlaceholder(/설명/).first();
  if (await typeDesc.isVisible().catch(() => false)) {
    await typeDesc.fill('BQA Test Volume Group Type');
  }
  const publicSwitch = typeForm.getByRole('switch').first();
  if (await publicSwitch.isVisible().catch(() => false)
    && await publicSwitch.getAttribute('aria-checked') !== 'true') {
    await publicSwitch.click();
  }
  await submitCreateForm(
    page,
    typeForm,
    (url, method) => method === 'POST' && /\/block-storage\/volume-group-types(?:\?|$)/.test(url),
    `볼륨 그룹 타입 ${targetVgtName} 생성`,
  );
  await findTableRow(page, targetVgtName);
  saveIdsEnv(IDS_KEYS.VOLUME_GROUP_TYPE_NAME, targetVgtName);
  createdResource(IDS_KEYS.VOLUME_GROUP_TYPE_NAME, targetVgtName);
  detail({ name: targetVgtName, project: targetProject });
  });

  const targetVgName = generateResourceName('vg');
  await step(3, 4, '볼륨 그룹 생성', async () => {
  await openContrabassMenuList(page, CONTRABASS_MENU.volumeGroup, targetProject);
  await clickListCreate(page);
  const groupForm = await waitForCreateSurface(page, /볼륨 그룹 생성|Create Volume Group/);
  await fillPlaceholder(groupForm, /이름을 입력해 주세요|이름/, targetVgName);
  const groupDesc = groupForm.getByPlaceholder(/설명을 입력해 주세요|설명/).first();
  if (await groupDesc.isVisible().catch(() => false)) {
    await groupDesc.fill('BQA Test Volume Group');
  }
  await selectByLabel(groupForm, /볼륨 그룹 타입|Volume Group Type/, targetVgtName);

  // CONT-04_03_02: 볼륨 타입은 표+검색. placeholder `/입력/`은 이름 칸과 겹치므로 쓰지 않는다.
  const volumeTypeSearch = groupForm
    .getByPlaceholder(/항목 이름 또는 값을 입력해 주세요|Please enter/)
    .first();
  await expect(volumeTypeSearch).toBeVisible({ timeout: 15_000 });
  await volumeTypeSearch.fill(volumeTypeName);
  const semanticSearch = groupForm.getByRole('button', { name: /검색|Search/ }).first();
  const legacySearch = groupForm.locator('.ant-input-search-button').first();
  if (await semanticSearch.isVisible().catch(() => false)) {
    await semanticSearch.click();
  } else if (await legacySearch.isVisible().catch(() => false)) {
    await legacySearch.click();
  } else {
    await volumeTypeSearch.press('Enter');
  }
  const volumeTypeRow = groupForm.locator('tbody tr').filter({ hasText: volumeTypeName }).first();
  await expect(volumeTypeRow).toBeVisible({ timeout: 20_000 });
  await volumeTypeRow.locator('.ant-checkbox, input[type="checkbox"]').first().click();

  const namedAzCombobox = groupForm.getByRole('combobox', {
    name: /가용성 존|Availability Zone/i,
  }).first();
  const azItem = groupForm.locator('.ant-form-item, .form-item')
    .filter({ hasText: /가용성 존|Availability Zone/ })
    .first();
  await expect(azItem).toBeVisible({ timeout: 10_000 });
  const fallbackAzCombobox = azItem
    .getByRole('combobox')
    .or(azItem.locator('.ant-select-selector'))
    .first();
  const azCombobox = await namedAzCombobox.isVisible().catch(() => false)
    ? namedAzCombobox
    : fallbackAzCombobox;
  await azCombobox.click();
  const roleAzOption = page.getByRole('option').first();
  const legacyAzOption = page.locator('.ant-select-dropdown:visible .ant-select-item-option').first();
  const azOption = await roleAzOption.isVisible().catch(() => false)
    ? roleAzOption
    : legacyAzOption;
  await expect(azOption).toBeVisible({ timeout: 10_000 });
  await azOption.click();

  await submitCreateForm(
    page,
    groupForm,
    (url, method) => method === 'POST' && /\/block-storage\/volume-groups(?:\?|$)/.test(url),
    `볼륨 그룹 ${targetVgName} 생성`,
  );
  saveIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME, targetVgName);
  createdResource(IDS_KEYS.VOLUME_GROUP_NAME, targetVgName);
  detail({ name: targetVgName, type: targetVgtName, volumeType: volumeTypeName });
  });
  await step(4, 4, '볼륨 그룹 AVAILABLE 확인', async () => {
  await new CinderPage(page).waitUntilVolumeGroupAvailable(targetVgName);
  await openContrabassMenuList(page, CONTRABASS_MENU.volumeGroup, targetProject, true);
  const row = await findTableRow(page, targetVgName);
  await expect(row).toContainText(/AVAILABLE|사용 가능|사용가능/i);
  await captureStep(page, testInfo, 'INT-CON-037-success');
  });
}
