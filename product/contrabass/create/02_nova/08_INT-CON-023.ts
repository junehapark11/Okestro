import {
  expect,
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, resource, step } from '../../../../common/log/contrabass-run-log';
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
import {
  openPreparedGuestConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { createNovaInstanceSteps, findVolumeSnapshotByPrefix } from './nova-ui';

const GUEST_USERNAME = TEST_ENV.guestUsername || 'root';
const GUEST_PASSWORD = TEST_ENV.guestPassword || 'cloud1234';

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
  await step(1, 7, '게스트 데이터 준비', async () => {
    detail({ instance: instanceName, project: TEST_ENV.projectName });
    await prepareInstanceSnapshotGuest(page, context, instanceName, testInfo);
  });

  const snapshotName = generateResourceName('inst-snap');
  await step(2, 7, '인스턴스 스냅샷 생성 폼 입력', async () => {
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
    detail({ name: snapshotName, instance: instanceName });
  });

  await step(3, 7, '인스턴스 스냅샷 생성 확인', async () => {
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

  await step(4, 7, '볼륨 스냅샷 생성 확인', async () => {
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
  await createNovaInstanceSteps(page, {
    role: 'DHCP',
    name: restoredName,
    description: 'BQA Test Snapshot Restore Instance',
    idsKey: IDS_KEYS.SNAPSHOT_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    instanceSnapshotName: snapshotName,
    enableNonstop: false,
  }, { form: 5, active: 6, total: 7, label: '복원 인스턴스' });
  await captureStep(page, testInfo, 'INT-CON-023-restored-instance');
  await step(7, 7, '복원 인스턴스 데이터 확인', () => (
    verifyRestoredSnapshotGuest(page, context, restoredName, testInfo)
  ));
}
