import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import { switchProject } from '../../utils';

export async function extendInstanceBootVolume(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  const portName = requireIdsEnv(IDS_KEYS.STATIC_PORT_NAME);
  assertCinderResourcesClean([IDS_KEYS.CINDER_017_VOLUME_NAME, IDS_KEYS.CINDER_017_INSTANCE_NAME]);
  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const volumeName = await createTrackedCinderResource(IDS_KEYS.CINDER_017_VOLUME_NAME, 'vol-boot',
    name => cinder.createVolume(data.projectName, {
      name,
      imageName: data.imageName,
      volumeTypeName: data.volumeTypeName,
      sizeGiB: settings.bootVolumeSizeGiB,
    }));
  await cinder.expectBootableVolumeAvailable(volumeName);
  const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_017_INSTANCE_NAME, 'inst-boot',
    name => cinder.createInstanceFromBootableVolume({
      name, volumeName, flavorName: data.flavorName, networkName, subnetName, portName,
    }));
  await cinder.expectInstanceRunning(instanceName);
  await cinder.expectInstanceAttachedVolumes(instanceName, [{ name: volumeName, sizeGiB: settings.bootVolumeSizeGiB }]);
  await cinder.extendVolume(volumeName, settings.extendedSizeGiB);
  await cinder.expectInstanceAttachedVolumes(instanceName, [{ name: volumeName, sizeGiB: settings.extendedSizeGiB }]);
  await captureStep(page, testInfo, 'INT-CON-017-success');
}
