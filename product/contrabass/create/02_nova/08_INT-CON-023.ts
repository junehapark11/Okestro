import {
  expect,
  type BrowserContext,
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
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction, waitForTableStatus } from '../../ui/table';
import { submitCreateForm, waitForCreateSurface } from '../../ui/form';
import { createNovaInstance, findInstanceRow } from '../../support/nova-instance';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { findVolumeSnapshotByPrefix } from './nova-ui';

const GUEST_USERNAME = TEST_ENV.guestUsername || 'root';
const GUEST_PASSWORD = TEST_ENV.guestPassword || 'cloud1234';

async function prepareInstanceSnapshotGuest(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  testInfo: TestInfo,
): Promise<void> {
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, GUEST_USERNAME, GUEST_PASSWORD);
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
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, GUEST_USERNAME, GUEST_PASSWORD);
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
  await prepareInstanceSnapshotGuest(page, context, instanceName, testInfo);

  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /인스턴스 스냅샷 생성|스냅샷 생성/);

  const modal = await waitForCreateSurface(
    page,
    /인스턴스 스냅샷 생성|스냅샷 생성|Create Instance Snapshot/i,
  );
  const snapshotName = generateResourceName('inst-snap');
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
  await waitForTableStatus(
    page,
    '/contrabass/compute/instance-snapshot',
    snapshotName,
    new RegExp(snapshotName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
    30 * 60_000,
    [30_000],
  );
  saveIdsEnv(IDS_KEYS.INSTANCE_SNAPSHOT_NAME, snapshotName);

  await openContrabassMenuList(page, CONTRABASS_MENU.instanceSnapshot);
  const snapshotRow = await findTableRow(page, snapshotName);
  await expect(snapshotRow).toBeVisible();
  await captureStep(page, testInfo, 'INT-CON-023-success');

  const volumeSnapshot = await findVolumeSnapshotByPrefix(
    page,
    `snapshot for ${snapshotName}`,
  );
  saveIdsEnv(IDS_KEYS.INSTANCE_VOLUME_SNAPSHOT_NAME, volumeSnapshot.name);
  await captureStep(page, testInfo, 'INT-CON-023-volume-snapshot');

  const restoredName = generateResourceName('vm-snap');
  await createNovaInstance(page, {
    role: 'DHCP',
    name: restoredName,
    description: 'BQA Test Snapshot Restore Instance',
    idsKey: IDS_KEYS.SNAPSHOT_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    instanceSnapshotName: snapshotName,
    enableNonstop: false,
  });
  await captureStep(page, testInfo, 'INT-CON-023-restored-instance');
  await verifyRestoredSnapshotGuest(page, context, restoredName, testInfo);
}
