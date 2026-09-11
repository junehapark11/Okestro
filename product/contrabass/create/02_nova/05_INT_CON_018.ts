import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import {
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  findTableRow,
  findVolumeSnapshotByPrefix,
  openRowAction,
} from '../../utils';

function formItem(root: Locator, label: RegExp): Locator {
  return root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function selectedNumber(select: Locator, label: string): Promise<number> {
  const text = (await select.locator('.ant-select-selection-item').innerText()).trim();
  const value = Number.parseInt(text, 10);
  if (!Number.isInteger(value)) {
    throw new Error(`${label} 값을 확인하지 못했습니다: ${text}`);
  }
  return value;
}

function twoDigits(value: number): string {
  return String(value).padStart(2, '0');
}

function scheduledSnapshotName(instanceName: string, scheduledAt: Date): string {
  const date = [
    twoDigits(scheduledAt.getFullYear() % 100),
    twoDigits(scheduledAt.getMonth() + 1),
    twoDigits(scheduledAt.getDate()),
  ].join('');
  const time = `${twoDigits(scheduledAt.getHours())}${twoDigits(scheduledAt.getMinutes())}00`;
  return `${instanceName.slice(0, 16)}-${date}-${time}`;
}

async function verifySnapshotInInstanceDetail(
  page: Page,
  testInfo: TestInfo,
  instanceRow: Locator,
  instanceName: string,
  snapshotName: string,
): Promise<void> {
  await instanceRow.getByRole('link', { name: instanceName, exact: true }).click();

  const roleTab = page.getByRole('tab', { name: /인스턴스 스냅샷/ }).first();
  const snapshotTab = await roleTab.isVisible().catch(() => false)
    ? roleTab
    : page.getByText('인스턴스 스냅샷', { exact: true }).first();
  await expect(snapshotTab).toBeVisible({ timeout: 20_000 });
  await snapshotTab.click();

  const snapshotRow = page.locator('tbody tr').filter({ hasText: snapshotName }).first();
  await expect(snapshotRow).toBeVisible({ timeout: 30_000 });
  await captureStep(page, testInfo, 'INT_CON_018-instance-snapshot-tab');
}

async function verifyScheduledVolumeSnapshot(
  page: Page,
  testInfo: TestInfo,
  instanceSnapshotName: string,
): Promise<void> {
  const snapshotNamePrefix = `snapshot for ${instanceSnapshotName}`;
  const snapshot = await findVolumeSnapshotByPrefix(page, snapshotNamePrefix);
  saveIdsEnv(IDS_KEYS.SCHEDULED_VOLUME_SNAPSHOT_NAME, snapshot.name);
  await captureStep(page, testInfo, 'INT_CON_018-volume-snapshot');
}

export async function verifySnapshotSchedule(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  await openMenuGroup(page, '컴퓨트');
  await clickMenuItem(page, '인스턴스');
  const row = await findTableRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /스냅샷 자동 생성/);

  const roleDialog = page
    .getByRole('dialog', { name: /스냅샷 자동 생성/ })
    .last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const toggle = modal.getByRole('switch').first();
  await expect(toggle).toHaveAttribute('aria-checked', 'true');

  for (const day of ['월', '화', '수', '목', '금', '토', '일']) {
    const checkbox = modal.getByRole('checkbox', { name: new RegExp(`^${day}(요일)?$`) }).first();
    await expect(checkbox).toBeVisible({ timeout: 10_000 });
    await expect(checkbox).toBeChecked();
  }

  const selectors = formItem(modal, /시간 선택/).locator('.ant-select');
  await expect(selectors).toHaveCount(2);
  const hour = await selectedNumber(selectors.nth(0), '스냅샷 자동 생성 시');
  const minute = await selectedNumber(selectors.nth(1), '스냅샷 자동 생성 분');
  const countSelect = formItem(modal, /스냅샷 생성 횟수/).locator('.ant-select').first();
  await expect(countSelect.locator('.ant-select-selection-item')).toHaveText(/^7(?:\s*회)?$/);

  await modal.getByRole('button', { name: /취소|닫기|Cancel|Close/ }).last().click();
  await expect(modal).toBeHidden({ timeout: 30_000 });

  const scheduledAt = new Date();
  scheduledAt.setHours(hour, minute, 0, 0);
  const waitUntilSchedule = scheduledAt.getTime() - Date.now();
  if (waitUntilSchedule > 0) {
    await page.waitForTimeout(waitUntilSchedule);
  }

  const snapshotName = scheduledSnapshotName(instanceName, scheduledAt);
  await verifySnapshotInInstanceDetail(
    page,
    testInfo,
    row,
    instanceName,
    snapshotName,
  );

  await clickMenuItem(page, '인스턴스 스냅샷');
  const snapshotRow = page.locator('tbody tr').filter({ hasText: snapshotName }).first();
  await expect(snapshotRow).toBeVisible({ timeout: 30_000 });
  await expect(snapshotRow.locator('td').nth(3)).toHaveText(/Yes|예/i);
  saveIdsEnv(IDS_KEYS.SCHEDULED_INSTANCE_SNAPSHOT_NAME, snapshotName);
  await captureStep(page, testInfo, 'INT_CON_018-success');
  await verifyScheduledVolumeSnapshot(page, testInfo, snapshotName);
}
