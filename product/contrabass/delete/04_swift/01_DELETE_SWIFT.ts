import { expect, type Locator, type Page } from '@playwright/test';

import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { getIdsEnv, IDS_KEYS, removeIdsEnv } from '../../support/env';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { clickListRefresh } from '../../ui/menu';
import { openRowAction, optionalRow } from '../../ui/table';
import { clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import {
  deleteListResource,
  waitForClickedDelete,
  type DeleteResourceOptions,
} from '../../support/delete';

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

/** 목록 로딩이 끝난 뒤 이름으로 검색해 행을 찾는다. 로딩 중에 "없음"으로 판단하지 않는다. */
async function visibleRowByHint(page: Page, hint: string): Promise<Locator | undefined> {
  await waitForContrabassListReady(page);
  return optionalRow(page, hint);
}

async function openStorageList(page: Page, menuName: string): Promise<void> {
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, menuName);
  await waitForContrabassListReady(page);
}

async function confirmResourceDelete(page: Page, resourceName: string): Promise<void> {
  const modal = page.locator('.ant-modal:visible').last();
  await expect(modal, `${resourceName} 삭제 확인`).toBeVisible({ timeout: 15_000 });
  const acknowledgement = modal.locator('.ant-checkbox-wrapper, label').filter({ hasText: /확인했습니다\.?|동의/ }).first();
  if (await acknowledgement.isVisible().catch(() => false)) {
    await acknowledgement.click();
  }
  const confirm = modal.getByRole('button', { name: /^(삭제|Delete|확인|OK)$/i }).last();
  const response = await waitForClickedDelete(page, () => confirm.click());
  if (response) await assertContrabassResponse(response, `${resourceName} 삭제`);
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

async function deleteVisibleRow(page: Page, row: Locator, resourceName: string): Promise<void> {
  await openRowAction(page, row, /삭제|Delete/i);
  await confirmResourceDelete(page, resourceName);
}

async function deleteMenuResource(page: Page, menuName: string, resourceName: string): Promise<void> {
  await openStorageList(page, menuName);
  const row = await visibleRowByHint(page, resourceName);
  if (!row) {
    console.log(`[Swift 삭제] ${menuName}에 ${resourceName}이(가) 없어 삭제를 건너뜁니다.`);
    return;
  }
  await deleteVisibleRow(page, row, resourceName);
  await expect.poll(async () => {
    await clickListRefresh(page);
    return Boolean(await visibleRowByHint(page, resourceName));
  }, { timeout: 5 * 60_000, intervals: [2_000, 5_000, 10_000] }).toBe(false);
}

/*
 * 백업 목록 검색이 볼륨 이름 칸까지 찾는지 보장되지 않으므로,
 * 검색으로 못 찾으면 검색을 풀고 현재 목록에서 행 텍스트로 다시 찾는다.
 */
async function findBackupRow(page: Page, hint: string): Promise<Locator | undefined> {
  const searched = await visibleRowByHint(page, hint);
  if (searched) return searched;
  await optionalRow(page, '');
  const row = page.locator('tbody tr').filter({ hasText: hint }).first();
  return await row.isVisible().catch(() => false) ? row : undefined;
}

async function waitForDeletableBackup(page: Page, hints: readonly string[]): Promise<Locator | undefined> {
  let found: Locator | undefined;
  let failure = '';
  let sawRow = false;
  await expect.poll(async () => {
    sawRow = false;
    for (const hint of hints) {
      const row = await findBackupRow(page, hint);
      if (!row) continue;
      sawRow = true;
      const text = (await row.innerText()).replace(/\s+/g, ' ');
      if (BACKUP_FAILED.test(text)) {
        failure = text;
        return true;
      }
      if (BACKUP_READY.test(text)) {
        found = row;
        return true;
      }
    }
    if (!sawRow) return true;
    await clickListRefresh(page);
    return false;
  }, { timeout: 5 * 60_000, intervals: [1_000, 2_000, 5_000] }).toBe(true);
  if (failure) throw new Error(`볼륨 백업이 실패 상태입니다: ${failure}`);
  return found;
}

async function deleteVolumeBackups(page: Page, hints: readonly string[], maxBackups = 5): Promise<void> {
  if (hints.length === 0) return;
  await openStorageList(page, '볼륨 백업');
  for (let index = 0; index < maxBackups; index += 1) {
    const row = await waitForDeletableBackup(page, hints);
    if (!row) {
      console.log(`[Swift 삭제] 남은 볼륨 백업이 없습니다 (${index}개 삭제): ${hints.join(', ')}`);
      return;
    }
    await deleteVisibleRow(page, row, '볼륨 백업');
    await expect(row).toHaveCount(0, { timeout: 30_000 });
  }
  for (const hint of hints) {
    if (await findBackupRow(page, hint)) {
      throw new Error(`볼륨 백업을 ${maxBackups}개 삭제한 뒤에도 남아 있습니다: ${hint}`);
    }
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

type SwiftBackupCleanup = {
  volumeKey: string;
  scheduleKey: string;
  resources: readonly [label: string, kind: 'instance' | 'volume', key: string][];
  maxBackups?: number;
};

const SWIFT_CLEANUPS: SwiftBackupCleanup[] = [
  {
    volumeKey: IDS_KEYS.SWIFT_VOLUME_NAME,
    scheduleKey: IDS_KEYS.SWIFT_BACKUP_SCHEDULE_NAME,
    resources: [
      ['복원 인스턴스', 'instance', IDS_KEYS.SWIFT_RESTORE_INSTANCE_NAME],
      ['원본 인스턴스', 'instance', IDS_KEYS.SWIFT_INSTANCE_NAME],
      ['복원 볼륨', 'volume', IDS_KEYS.SWIFT_RESTORED_VOLUME_NAME],
      ['연결 볼륨', 'volume', IDS_KEYS.SWIFT_VOLUME_NAME],
    ],
  },
  {
    volumeKey: IDS_KEYS.SWIFT_INCR_VOLUME_NAME,
    scheduleKey: IDS_KEYS.SWIFT_INCR_BACKUP_SCHEDULE_NAME,
    resources: [
      ['원본 인스턴스', 'instance', IDS_KEYS.SWIFT_INCR_INSTANCE_NAME],
      ['복원 볼륨', 'volume', IDS_KEYS.SWIFT_INCR_RESTORED_VOLUME_NAME],
      ['연결 볼륨', 'volume', IDS_KEYS.SWIFT_INCR_VOLUME_NAME],
    ],
    maxBackups: 10,
  },
];

async function deleteSwiftBackupResources(
  page: Page,
  cleanup: SwiftBackupCleanup,
): Promise<void> {
  const volumeName = getIdsEnv(cleanup.volumeKey);
  const scheduleName = getIdsEnv(cleanup.scheduleKey);
  const failures: DeleteFailure[] = [];
  const backupNames = [volumeName, scheduleName].filter((name): name is string => Boolean(name));

  const steps: Array<{ name: string; run: () => Promise<void> }> = [
    {
      name: scheduleName ?? '백업 스케줄',
      run: async () => {
        if (!scheduleName) return;
        await deleteMenuResource(page, '볼륨 백업 스케줄', scheduleName);
        removeIdsEnv(cleanup.scheduleKey);
      },
    },
    {
      name: backupNames.join(', ') || '볼륨 백업',
      run: () => deleteVolumeBackups(page, backupNames, cleanup.maxBackups),
    },
    ...cleanup.resources.map(([label, kind, key]) => ({
      name: getIdsEnv(key) ?? label,
      run: () => kind === 'instance' ? deleteTrackedInstance(page, key) : deleteTrackedVolume(page, key),
    })),
  ];

  for (const step of steps) {
    try {
      await step.run();
    } catch (error) {
      failures.push({
        name: step.name,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }

  if (failures.length > 0) {
    throw deleteFailuresError(failures);
  }
}

export async function deleteSwiftResources(page: Page): Promise<void> {
  const hasResource = SWIFT_CLEANUPS.some(cleanup => (
    getIdsEnv(cleanup.volumeKey)
    || getIdsEnv(cleanup.scheduleKey)
    || cleanup.resources.some(([, , key]) => getIdsEnv(key))
  ));
  if (!hasResource) {
    throw new Error('삭제할 Swift 자원 이름이 ids.env에 없습니다. Swift 생성 시나리오를 먼저 실행하세요.');
  }

  const failures: DeleteFailure[] = [];
  for (const cleanup of SWIFT_CLEANUPS) {
    try {
      await deleteSwiftBackupResources(page, cleanup);
    } catch (error) {
      failures.push({
        name: getIdsEnv(cleanup.volumeKey) ?? cleanup.volumeKey,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }
  if (failures.length > 0) {
    throw deleteFailuresError(failures);
  }
}
