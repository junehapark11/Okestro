import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import { ContrabassResponseError, switchProject } from '../../utils';

export async function restoreInstanceFromRootSnapshot(page: Page, testInfo: TestInfo): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const sourceInstanceName = requireIdsEnv(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME);
  assertCinderResourcesClean([IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME, IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME]);
  const cinder = new CinderPage(page);
  await switchProject(page, projectName);
  await cinder.expectInstanceRunning(sourceInstanceName);

  const snapshotName = await createTrackedCinderResource(IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME, 'snap-root',
    name => createRootSnapshot(cinder, sourceInstanceName, name));
  await cinder.expectSnapshotAvailable(snapshotName);
  const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME, 'inst-restore',
    name => cinder.createInstanceFromVolumeSnapshot(snapshotName, { name, flavorName, networkName }));
  await cinder.expectInstanceRunning(instanceName);
  await captureStep(page, testInfo, 'INT_CON_040-success');
}

async function createRootSnapshot(cinder: CinderPage, instanceName: string, snapshotName: string): Promise<void> {
  try {
    await cinder.createSnapshotFromAttachedRootVolume(instanceName, snapshotName);
  } catch (error) {
    if (!(error instanceof ContrabassResponseError) || error.status !== 400
      || !error.message.includes('COMMON_BAD_REQUEST')) throw error;
    console.warn(`[Cinder] ${snapshotName} 스냅샷 생성이 거절되어 목록 확인 후 한 번만 재시도합니다.`);
    if (await cinder.resourceExists(CINDER_PATHS.snapshot, snapshotName)) return;
    await cinder.createSnapshotFromAttachedRootVolume(instanceName, snapshotName);
  }
}
