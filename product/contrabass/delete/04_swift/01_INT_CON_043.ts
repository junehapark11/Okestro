import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';
import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import { getIdsEnv, IDS_KEYS, removeIdsEnv, requireIdsEnv } from '../../support/env';
import {
  assertContrabassResponse,
  clickListRefresh,
  deleteListResource,
  openRowAction,
  switchProject,
  type DeleteResourceOptions,
} from '../../utils';

const BACKUP_READY = /AVAILABLE|사용\s*가능/i;
const BACKUP_FAILED = /ERROR|FAILED|오류|실패/i;

const INSTANCE_DELETE: DeleteResourceOptions = {
  confirmationCheckbox: /부트 볼륨.*함께 삭제|Delete.*boot volume/i,
  responsePath: '/v1/contrabass/admin/compute/servers',
  expectedSuccessCount: 1,
  timeout: 15 * 60_000,
};

const VOLUME_DELETE: DeleteResourceOptions = {
  responsePath: '/v1/contrabass/admin/block-storage/volumes',
  expectedSuccessCount: 1,
  timeout: 15 * 60_000,
};

async function visibleRowByHint(page: Page, hint: string): Promise<Locator | undefined> {
  const row = page.locator('tbody tr').filter({ hasText: hint }).first();
  return await row.isVisible().catch(() => false) ? row : undefined;
}

async function findOptionalRow(page: Page, hint: string): Promise<Locator | undefined> {
  return visibleRowByHint(page, hint);
}

async function confirmResourceDelete(page: Page, resourceName: string): Promise<void> {
  const modal = page.locator('.ant-modal:visible').last();
  await expect(modal, `${resourceName} 삭제 확인`).toBeVisible({ timeout: 15_000 });
  const acknowledgement = modal.locator('.ant-checkbox-wrapper, label').filter({ hasText: /확인했습니다\.?|동의/ }).first();
  if (await acknowledgement.isVisible().catch(() => false)) {
    await acknowledgement.click();
  }
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'DELETE' && /\/v1\/contrabass\//.test(response.url())
  ), { timeout: 30_000 }).catch(() => undefined);
  const confirm = modal.getByRole('button', { name: /^(삭제|Delete|확인|OK)$/i }).last();
  const [response] = await Promise.all([responsePromise, confirm.click()]);
  if (response) await assertContrabassResponse(response, `${resourceName} 삭제`);
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

async function deleteVisibleRow(page: Page, row: Locator, resourceName: string): Promise<void> {
  await openRowAction(page, row, /삭제|Delete/i);
  await confirmResourceDelete(page, resourceName);
}

async function deleteMenuResource(page: Page, menuName: string, resourceName: string): Promise<void> {
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, menuName);
  const row = await findOptionalRow(page, resourceName);
  if (!row) return;
  await deleteVisibleRow(page, row, resourceName);
  await expect.poll(async () => {
    await clickListRefresh(page);
    return Boolean(await visibleRowByHint(page, resourceName));
  }, { timeout: 5 * 60_000, intervals: [2_000, 5_000, 10_000] }).toBe(false);
}

async function waitForDeletableBackup(page: Page, hints: readonly string[]): Promise<Locator | undefined> {
  const deadline = Date.now() + 5 * 60_000;
  while (Date.now() < deadline) {
    let sawRow = false;
    for (const hint of hints) {
      const row = await visibleRowByHint(page, hint);
      if (!row) continue;
      sawRow = true;
      const text = (await row.innerText()).replace(/\s+/g, ' ');
      if (BACKUP_FAILED.test(text)) {
        throw new Error(`볼륨 백업이 실패 상태입니다: ${text}`);
      }
      if (BACKUP_READY.test(text)) return row;
    }
    if (!sawRow) return undefined;
    await clickListRefresh(page);
    await page.waitForTimeout(5_000);
  }
  throw new Error(`볼륨 백업이 삭제 가능 상태가 되지 않았습니다: ${hints.join(', ')}`);
}

async function deleteVolumeBackups(page: Page, hints: readonly string[]): Promise<void> {
  if (hints.length === 0) return;
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, '볼륨 백업');
  for (let index = 0; index < 5; index += 1) {
    const row = await waitForDeletableBackup(page, hints);
    if (!row) return;
    await deleteVisibleRow(page, row, '볼륨 백업');
    await page.waitForTimeout(2_000);
  }
}

async function deleteTrackedInstance(page: Page, key: string): Promise<void> {
  const name = getIdsEnv(key);
  if (!name) return;
  await deleteListResource(page, CINDER_PATHS.instance, name, INSTANCE_DELETE);
  removeIdsEnv(key);
}

async function deleteTrackedVolume(page: Page, key: string): Promise<void> {
  const name = getIdsEnv(key);
  if (!name) return;
  await new CinderPage(page).expectVolumesDeletable([name]);
  await deleteListResource(page, CINDER_PATHS.volume, name, VOLUME_DELETE);
  removeIdsEnv(key);
}

export async function deleteSwiftVolumeBackupResources(page: Page, testInfo: TestInfo): Promise<void> {
  await switchProject(page, requireIdsEnv(IDS_KEYS.PROJECT_NAME));
  const volumeName = getIdsEnv(IDS_KEYS.SWIFT_VOLUME_NAME);
  const scheduleName = getIdsEnv(IDS_KEYS.SWIFT_BACKUP_SCHEDULE_NAME);
  const failures: string[] = [];

  const steps: Array<[string, () => Promise<void>]> = [
    ['백업 스케줄', async () => {
      if (!scheduleName) return;
      await deleteMenuResource(page, '볼륨 백업 스케줄', scheduleName);
      removeIdsEnv(IDS_KEYS.SWIFT_BACKUP_SCHEDULE_NAME);
    }],
    ['볼륨 백업', () => deleteVolumeBackups(page, [volumeName, scheduleName].filter((name): name is string => Boolean(name)))],
    ['복원 인스턴스', () => deleteTrackedInstance(page, IDS_KEYS.SWIFT_RESTORE_INSTANCE_NAME)],
    ['복원 볼륨', () => deleteTrackedVolume(page, IDS_KEYS.SWIFT_RESTORED_VOLUME_NAME)],
    ['원본 인스턴스', () => deleteTrackedInstance(page, IDS_KEYS.SWIFT_INSTANCE_NAME)],
    ['연결 볼륨', () => deleteTrackedVolume(page, IDS_KEYS.SWIFT_VOLUME_NAME)],
  ];

  for (const [label, step] of steps) {
    try {
      await step();
    } catch (error) {
      failures.push(`${label}: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  if (failures.length > 0) {
    throw new Error(`Swift 삭제 ${failures.length}건 실패. 실패한 자원은 ids.env에 유지됩니다.\n- ${failures.join('\n- ')}`);
  }
  await captureStep(page, testInfo, 'INT-CON-043-delete-success');
}
