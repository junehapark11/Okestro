import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  cinderVolumePrerequisites,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS } from '../../support/env';
import { switchProject } from '../../utils';

export async function restoreVolumeFromSnapshot(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderVolumePrerequisites();
  const settings = CINDER_SETTINGS;
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME, IDS_KEYS.CINDER_058_SNAPSHOT_NAME, IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME,
  ]);
  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);

  const volumeName = await createTrackedCinderResource(IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME, 'vol-snap',
    name => cinder.createVolume(data.projectName, {
      name, volumeTypeName: data.volumeTypeName, sizeGiB: settings.standaloneSizeGiB,
    }));
  await cinder.expectVolumeAvailable(volumeName);
  const snapshotName = await createTrackedCinderResource(IDS_KEYS.CINDER_058_SNAPSHOT_NAME, 'snap-vol',
    name => cinder.createSnapshotFromVolume(volumeName, name));
  await cinder.expectSnapshotAvailable(snapshotName);
  await createTrackedCinderResource(IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME, 'vol-restore',
    name => cinder.createVolumeFromSnapshot(snapshotName, data.projectName, {
      name, sizeGiB: settings.standaloneSizeGiB, volumeTypeName: data.volumeTypeName,
    }));
  await captureStep(page, testInfo, 'INT-CON-058-success');
}
