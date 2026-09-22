import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS } from '../../support/env';
import { switchProject } from '../../utils';

export async function createMultipleAttachedVolumes(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME,
    IDS_KEYS.CINDER_DATA_VOLUME_1_NAME,
    IDS_KEYS.CINDER_DATA_VOLUME_2_NAME,
  ]);
  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME, 'inst-vol',
    name => cinder.createInstance({ ...data, name, bootVolumeSizeGiB: settings.bootVolumeSizeGiB }));
  await cinder.expectInstanceRunning(instanceName);
  const volumes: { name: string; sizeGiB: string }[] = [];
  for (const [key, resourceType] of [
    [IDS_KEYS.CINDER_DATA_VOLUME_1_NAME, 'vol-data1'],
    [IDS_KEYS.CINDER_DATA_VOLUME_2_NAME, 'vol-data2'],
  ] as const) {
    const volumeName = await createTrackedCinderResource(key, resourceType,
      name => cinder.createVolume(data.projectName, {
        name,
        imageName: data.imageName,
        volumeTypeName: data.volumeTypeName,
        sizeGiB: settings.bootVolumeSizeGiB,
      }));
    await cinder.expectVolumeAvailable(volumeName);
    await cinder.attachVolume(instanceName, volumeName);
    volumes.push({ name: volumeName, sizeGiB: settings.bootVolumeSizeGiB });
  }
  await cinder.expectInstanceAttachedVolumes(instanceName, volumes);
  await captureStep(page, testInfo, 'INT_CON_039-success');
}
