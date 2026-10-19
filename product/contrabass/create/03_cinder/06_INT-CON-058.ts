import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  cinderVolumePrerequisites,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS } from '../../support/env';

export async function restoreVolumeFromSnapshot(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderVolumePrerequisites();
  const settings = CINDER_SETTINGS;
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME, IDS_KEYS.CINDER_058_SNAPSHOT_NAME, IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME,
  ]);
  const cinder = new CinderPage(page);

  const volumeName = await step(1, 3, '원본 볼륨 생성', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME, 'vol-snap',
      volume => cinder.createVolume(data.projectName, {
        name: volume, volumeTypeName: data.volumeTypeName, sizeGiB: settings.standaloneSizeGiB,
      }));
    await cinder.expectVolumeAvailable(name);
    detail({ name, sizeGiB: settings.standaloneSizeGiB, type: data.volumeTypeName });
    return name;
  });
  const snapshotName = await step(2, 3, '볼륨 스냅샷 생성', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_058_SNAPSHOT_NAME, 'snap-vol',
      snapshot => cinder.createSnapshotFromVolume(volumeName, snapshot));
    await cinder.expectSnapshotAvailable(name);
    detail({ name, volume: volumeName });
    return name;
  });
  await step(3, 3, '스냅샷으로 볼륨 복원', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME, 'vol-restore',
      volume => cinder.createVolumeFromSnapshot(snapshotName, data.projectName, {
        name: volume, sizeGiB: settings.standaloneSizeGiB, volumeTypeName: data.volumeTypeName,
      }));
    detail({ name, snapshot: snapshotName });
    await captureStep(page, testInfo, 'INT-CON-058-success');
  });
}
