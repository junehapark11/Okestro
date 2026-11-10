import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import {
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { findTableRow, openRowAction } from '../../ui/table';
import { findVolumeSnapshotByPrefix } from './nova-ui';

const SNAPSHOT_WAIT_OVERLAY_ID = 'contrabass-snapshot-schedule-wait-overlay';
// 예약 시각 이후 스냅샷이 실제로 만들어질 때까지 기다리는 최대 시간.
const SNAPSHOT_CREATE_TIMEOUT_MS = 5 * 60_000;

function formItem(root: Locator, label: RegExp): Locator {
  return root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function showSnapshotWaitOverlay(
  page: Page,
  scheduledAt: Date,
): Promise<() => Promise<void>> {
  const scheduledTime = scheduledAt.toLocaleTimeString('ko-KR', {
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });

  await page.evaluate(({ id, time }) => {
    document.getElementById(id)?.remove();
    if (!document.body) return;

    const overlay = document.createElement('div');
    overlay.id = id;
    overlay.setAttribute('role', 'status');
    Object.assign(overlay.style, {
      position: 'fixed',
      inset: '0',
      zIndex: '2147483647',
      display: 'flex',
      alignItems: 'flex-start',
      justifyContent: 'center',
      paddingTop: '24px',
      background: 'rgba(15, 23, 42, 0.12)',
      cursor: 'wait',
    });

    const message = document.createElement('div');
    message.textContent = `인스턴스 스냅샷 예약 생성 시간까지 대기 중입니다. 예정 시각: ${time}`;
    Object.assign(message.style, {
      padding: '12px 20px',
      borderRadius: '8px',
      background: '#111827',
      color: '#ffffff',
      fontSize: '14px',
      fontWeight: '600',
      boxShadow: '0 4px 16px rgba(0, 0, 0, 0.25)',
    });
    overlay.append(message);
    document.body.append(overlay);
  }, { id: SNAPSHOT_WAIT_OVERLAY_ID, time: scheduledTime });

  return async () => {
    await page.evaluate((id) => {
      document.getElementById(id)?.remove();
    }, SNAPSHOT_WAIT_OVERLAY_ID).catch(() => undefined);
  };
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

  /*
   * 스케줄러는 예약 시각 정각이 아니라 조금 뒤에 스냅샷을 만들 수 있다.
   * 예약 시각 이후 최대 5분 동안, 다른 탭을 눌렀다가 돌아와 목록을 다시 불러오며 기다린다.
   */
  const snapshotRow = page.locator('tbody tr').filter({ hasText: snapshotName }).first();
  const detailTab = page.getByRole('tab', { name: /세부 정보/ }).first();
  await expect.poll(async () => {
    if (await snapshotRow.isVisible().catch(() => false)) return true;
    if (await detailTab.isVisible().catch(() => false)) await detailTab.click();
    await snapshotTab.click();
    return snapshotRow.isVisible({ timeout: 5_000 }).catch(() => false);
  }, {
    timeout: SNAPSHOT_CREATE_TIMEOUT_MS,
    intervals: [5_000, 10_000, 15_000],
    message: `예약 시각 이후 ${SNAPSHOT_CREATE_TIMEOUT_MS / 60_000}분 안에 인스턴스 스냅샷 ${snapshotName}이(가) 생성되지 않았습니다.`,
  }).toBe(true);
  await captureStep(page, testInfo, 'INT-CON-018-instance-snapshot-tab');
}

async function verifyScheduledVolumeSnapshot(
  page: Page,
  testInfo: TestInfo,
  instanceSnapshotName: string,
): Promise<void> {
  const snapshotNamePrefix = `snapshot for ${instanceSnapshotName}`;
  const snapshot = await findVolumeSnapshotByPrefix(page, snapshotNamePrefix);
  saveIdsEnv(IDS_KEYS.SCHEDULED_VOLUME_SNAPSHOT_NAME, snapshot.name);
  await captureStep(page, testInfo, 'INT-CON-018-volume-snapshot');
}

export async function verifySnapshotSchedule(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  const { row, scheduledAt } = await step(1, 4, '스냅샷 자동 생성 설정 확인', async () => {
    await openMenuGroup(page, '컴퓨트');
    await clickMenuItem(page, '인스턴스');
    const instanceRow = await findTableRow(page, instanceName);
    await expect(instanceRow).toContainText(/ACTIVE|활성/i);
    await openRowAction(page, instanceRow, /스냅샷 자동 생성/);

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

    const at = new Date();
    at.setHours(hour, minute, 0, 0);
    detail({ instance: instanceName, project: TEST_ENV.projectName, days: '월~일', count: 7, time: `${String(hour).padStart(2, '0')}:${String(minute).padStart(2, '0')}` });
    return { row: instanceRow, scheduledAt: at };
  });

  await step(2, 4, '스냅샷 예약 시각 대기', async () => {
    const waitUntilSchedule = scheduledAt.getTime() - Date.now();
    if (waitUntilSchedule > 0) {
      const removeWaitOverlay = await showSnapshotWaitOverlay(page, scheduledAt);
      try {
        await page.waitForTimeout(waitUntilSchedule);
      } finally {
        await removeWaitOverlay();
      }
    }
  });

  const snapshotName = scheduledSnapshotName(instanceName, scheduledAt);
  await step(3, 4, '인스턴스 스냅샷 생성 확인', async () => {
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
    // "스냅샷 자동 생성 여부" 열 위치는 환경마다 달라(306은 4번째 칸이 생성 일시) 칸 번호 대신 Yes/예 칸이 있는지로 확인한다.
    await expect(
      snapshotRow.locator('td').filter({ hasText: /^\s*(?:Yes|예)\s*$/i }),
      `자동 생성 스냅샷 ${snapshotName} 행에 Yes(자동 생성) 표시가 있어야 합니다.`,
    ).not.toHaveCount(0);
    saveIdsEnv(IDS_KEYS.SCHEDULED_INSTANCE_SNAPSHOT_NAME, snapshotName);
    resource('CREATED', 'instance_snapshot', snapshotName);
    await captureStep(page, testInfo, 'INT-CON-018-success');
  });
  await step(4, 4, '볼륨 스냅샷 생성 확인', () => (
    verifyScheduledVolumeSnapshot(page, testInfo, snapshotName)
  ));
}
