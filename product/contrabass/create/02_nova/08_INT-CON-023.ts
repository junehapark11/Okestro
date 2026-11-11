import {
  expect,
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction, waitForTableStatus } from '../../ui/table';
import { submitCreateForm, waitForCreateSurface } from '../../ui/form';
import { findInstanceRow } from '../../support/nova-instance';
import { isContrabassAuthError } from '../../support/session-retry';
import {
  openPreparedGuestConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { createReadyInstance, presetBootSource, presetInstanceOptions } from '../../support/instance-create';
import { findVolumeSnapshotByPrefix } from './nova-ui';

const GUEST_USERNAME = TEST_ENV.guestUsername || 'root';
const GUEST_PASSWORD = TEST_ENV.guestPassword || 'cloud1234';

/** 토큰 만료로 다시 로그인되면서 생성 창이 사라진 경우인지 본다. */
function isSessionInterruption(error: unknown): boolean {
  if (isContrabassAuthError(error)) return true;
  const message = error instanceof Error ? error.message : String(error);
  return /확인 버튼|생성 버튼|화면에 없습니다|TOKEN_EXPIRED|토큰이 만료/.test(message);
}

/** 인스턴스 행 작업 "인스턴스 스냅샷 생성" 창을 열어 이름을 넣고 확인까지 누른다. */
async function submitInstanceSnapshot(
  page: Page,
  instanceName: string,
  snapshotName: string,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /인스턴스 스냅샷 생성|스냅샷 생성/);

  const modal = await waitForCreateSurface(
    page,
    /인스턴스 스냅샷 생성|스냅샷 생성|Create Instance Snapshot/i,
  );
  const name = modal.getByLabel(/이름/).first()
    .or(modal.getByPlaceholder(/이름/).first());
  await expect(name).toBeVisible({ timeout: 10_000 });
  await name.fill(snapshotName);

  await submitCreateForm(
    page,
    modal,
    (url, method) => method === 'POST'
      && /\/compute\/servers\/snapshots(?:\?|$)|\/compute\/instance-snapshots?(?:\?|$)/.test(url),
    '인스턴스 스냅샷 생성',
    45_000,
  );
}

async function prepareInstanceSnapshotGuest(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  testInfo: TestInfo,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  const consolePage = await openPreparedGuestConsole(
    page,
    context,
    instanceName,
    row,
    GUEST_USERNAME,
    GUEST_PASSWORD,
  );
  try {
    await runGuestConsoleCommands(consolePage, ['bash main.sh']);
    await consolePage.waitForTimeout(5_000);
    await runGuestConsoleCommands(consolePage, ['4']);
    await consolePage.waitForTimeout(5_000);
    await runGuestConsoleCommands(consolePage, ['1']);
    await consolePage.waitForTimeout(5_000);
    await consolePage.keyboard.press('Enter');
    await consolePage.waitForTimeout(5_000);
    await runGuestConsoleCommands(consolePage, ['0']);
    await consolePage.waitForTimeout(5_000);
    await runGuestConsoleCommands(consolePage, ['cat /mnt/mydata/isnap.txt']);
    await captureStep(consolePage, testInfo, 'INT-CON-023-guest-prepare');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

async function verifyRestoredSnapshotGuest(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  testInfo: TestInfo,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  const consolePage = await openPreparedGuestConsole(
    page,
    context,
    instanceName,
    row,
    GUEST_USERNAME,
    GUEST_PASSWORD,
  );
  try {
    await runGuestConsoleCommands(consolePage, ['cat /mnt/mydata/isnap.txt']);
    await captureStep(consolePage, testInfo, 'INT-CON-023-restored-guest');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

export async function createInstanceSnapshot(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  await step(1, 6, '게스트 데이터 준비', async () => {
    detail({ instance: instanceName, project: TEST_ENV.projectName });
    await prepareInstanceSnapshotGuest(page, context, instanceName, testInfo);
  });

  const snapshotName = generateResourceName('inst-snap');
  await step(2, 6, '인스턴스 스냅샷 생성 폼 입력', async () => {
    // 토큰 만료(401)면 공용 재시도가 다시 로그인하며 대시보드로 이동해 생성 창이 닫힌다.
    // 그 경우 창이 없어 "확인 버튼" 오류가 나므로, 생성 창 열기부터 한 번 더 시도한다.
    for (let attempt = 1; attempt <= 2; attempt += 1) {
      try {
        await submitInstanceSnapshot(page, instanceName, snapshotName);
        break;
      } catch (error) {
        if (attempt >= 2 || !isSessionInterruption(error)) throw error;
        console.log(` >> 인스턴스 스냅샷 생성 중 세션이 끊겨(토큰 만료 등) 생성 창부터 다시 시도합니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`);
      }
    }
    detail({ name: snapshotName, instance: instanceName });
  });

  await step(3, 6, '인스턴스 스냅샷 생성 확인', async () => {
    await waitForTableStatus(
      page,
      '/contrabass/compute/instance-snapshot',
      snapshotName,
      new RegExp(snapshotName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      30 * 60_000,
      [30_000],
    );
    saveIdsEnv(IDS_KEYS.INSTANCE_SNAPSHOT_NAME, snapshotName);
    resource('CREATED', 'instance_snapshot', snapshotName);

    await openContrabassMenuList(page, CONTRABASS_MENU.instanceSnapshot);
    const snapshotRow = await findTableRow(page, snapshotName);
    await expect(snapshotRow).toBeVisible();
    await captureStep(page, testInfo, 'INT-CON-023-success');
  });

  await step(4, 6, '볼륨 스냅샷 생성 확인', async () => {
    const volumeSnapshot = await findVolumeSnapshotByPrefix(
      page,
      `snapshot for ${snapshotName}`,
    );
    saveIdsEnv(IDS_KEYS.INSTANCE_VOLUME_SNAPSHOT_NAME, volumeSnapshot.name);
    resource('CREATED', 'volume_snapshot', volumeSnapshot.name);
    detail({ name: volumeSnapshot.name });
    await captureStep(page, testInfo, 'INT-CON-023-volume-snapshot');
  });

  const restoredName = generateResourceName('vm-snap');
  await step(5, 6, '복원 인스턴스 생성', async () => {
    await createReadyInstance(page, IDS_KEYS.SNAPSHOT_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name: restoredName,
      description: 'BQA Test Snapshot Restore Instance',
      source: presetBootSource('instanceSnapshot', snapshotName),
      enableNonstop: false,
    });
    detail({ name: restoredName, snapshot: snapshotName });
    await findTableRow(page, restoredName);
  });
  await captureStep(page, testInfo, 'INT-CON-023-restored-instance');
  await step(6, 6, '복원 인스턴스 데이터 확인', () => (
    verifyRestoredSnapshotGuest(page, context, restoredName, testInfo)
  ));
}
