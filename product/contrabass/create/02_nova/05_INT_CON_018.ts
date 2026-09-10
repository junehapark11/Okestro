import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  assertContrabassResponse,
  findInstanceRow,
  findTableRow,
  openRowAction,
  selectDropdownOption,
  waitForTableStatus,
} from '../../utils';

function formItem(root: Locator, label: RegExp): Locator {
  return root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

export async function verifySnapshotSchedule(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  let row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /스냅샷 자동 생성/);

  const modal = page.getByRole('dialog').last()
    .or(page.locator('.ant-modal:visible').last());
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const toggle = modal.getByRole('switch').first();
  if (await toggle.getAttribute('aria-checked') !== 'true') await toggle.click();

  for (const day of ['월', '화', '수', '목', '금', '토', '일']) {
    const checkbox = modal.getByRole('checkbox', { name: new RegExp(`^${day}(요일)?$`) }).first();
    await expect(checkbox).toBeVisible({ timeout: 10_000 });
    await checkbox.check();
    await expect(checkbox).toBeChecked();
  }

  const target = new Date(Date.now() + 5 * 60_000);
  const hour = String(target.getHours());
  const minute = String(target.getMinutes()).padStart(2, '0');
  const selectors = formItem(modal, /시간 선택/).locator('.ant-select');
  await expect(selectors).toHaveCount(2);
  await selectDropdownOption(selectors.nth(0), new RegExp(`^0?${hour}$`));
  await selectDropdownOption(selectors.nth(1), new RegExp(`^${minute}$`));
  await selectDropdownOption(
    formItem(modal, /스냅샷 생성 횟수/).locator('.ant-select').first(),
    /^7(?:\s*회)?$/,
  );

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'PUT'
    && /\/compute\/servers\/schedules\/[^/]+$/.test(new URL(response.url()).pathname)
  ), { timeout: 45_000 });
  const submit = modal.getByRole('button', { name: /확인|저장|수정/ }).last();
  await expect(submit).toBeEnabled();
  await submit.click();
  await assertContrabassResponse(await responsePromise, '스냅샷 자동 생성 설정');
  await expect(modal).toBeHidden({ timeout: 30_000 });

  row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/YES|Y|예/i);
  await row.getByRole('link', { name: instanceName, exact: true }).click();
  const schedule = page.getByText(/스냅샷 자동 생성/)
    .locator('xpath=ancestor::*[self::li or self::div][1]');
  await expect(schedule.first()).toContainText(/ACTIVE|활성/i, { timeout: 20_000 });
  await expect(schedule.first()).toContainText(new RegExp(`${hour.padStart(2, '0')}:${minute}`));

  await waitForTableStatus(
    page,
    '/contrabass/compute/instance-snapshot',
    instanceName,
    /ACTIVE|활성/i,
    10 * 60_000,
  );
  const snapshotRow = await findTableRow(page, instanceName);
  const snapshotName = (await snapshotRow.locator('td').nth(1).innerText()).trim();
  if (!snapshotName) throw new Error('자동 생성된 인스턴스 스냅샷 이름을 확인하지 못했습니다.');
  saveIdsEnv(IDS_KEYS.SCHEDULED_INSTANCE_SNAPSHOT_NAME, snapshotName);
  await captureStep(page, testInfo, 'INT_CON_018-success');
}
