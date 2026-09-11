import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  assertContrabassResponse,
  findInstanceRow,
  findTableRow,
  findVolumeSnapshotByPrefix,
  openContrabassList,
  openRowAction,
  waitForTableStatus,
} from '../../utils';

export async function createInstanceSnapshot(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /인스턴스 스냅샷 생성|스냅샷 생성/);

  const modal = page.getByRole('dialog').last()
    .or(page.locator('.ant-modal:visible').last());
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const snapshotName = generateResourceName('inst-snap');
  const name = modal.getByLabel(/이름/).first()
    .or(modal.getByPlaceholder(/이름/).first());
  await expect(name).toBeVisible({ timeout: 10_000 });
  await name.fill(snapshotName);

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/instance-snapshots?(?:\?|$)|\/images\/instance-snapshots?(?:\?|$)/.test(response.url())
  ), { timeout: 45_000 });
  await modal.getByRole('button', { name: /생성|확인/ }).last().click();
  await assertContrabassResponse(await responsePromise, '인스턴스 스냅샷 생성');
  saveIdsEnv(IDS_KEYS.INSTANCE_SNAPSHOT_NAME, snapshotName);

  await waitForTableStatus(
    page,
    '/contrabass/compute/instance-snapshot',
    snapshotName,
    /ACTIVE|활성/i,
    8 * 60_000,
  );
  await openContrabassList(page, '/contrabass/compute/instance-snapshot');
  const snapshotRow = await findTableRow(page, snapshotName);
  await expect(snapshotRow).toContainText(/ACTIVE|활성/i);
  await captureStep(page, testInfo, 'INT_CON_023-success');

  const volumeSnapshot = await findVolumeSnapshotByPrefix(
    page,
    `snapshot for ${snapshotName}`,
  );
  saveIdsEnv(IDS_KEYS.INSTANCE_VOLUME_SNAPSHOT_NAME, volumeSnapshot.name);
  await captureStep(page, testInfo, 'INT_CON_023-volume-snapshot');
}
