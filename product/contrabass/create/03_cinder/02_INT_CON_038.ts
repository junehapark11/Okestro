import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { switchProject } from '../../utils';

export async function createMultiAttachResources(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  const instanceNames = [
    requireIdsEnv(IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME),
    requireIdsEnv(IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME),
  ];
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME,
    IDS_KEYS.CINDER_MULTI_VOLUME_NAME,
  ]);

  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  for (const instanceName of instanceNames) {
    await cinder.expectInstanceRunning(instanceName);
  }

  const volumeTypeName = await createTrackedCinderResource(
    IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME,
    'vt-ma',
    name => cinder.createMultiAttachVolumeType(name, TEST_ENV.storageBackendName),
  );
  const volumeName = await createTrackedCinderResource(IDS_KEYS.CINDER_MULTI_VOLUME_NAME, 'vol-multi',
    name => cinder.createVolume(data.projectName, {
      name,
      volumeTypeName,
      sizeGiB: settings.multiAttachSizeGiB,
    }));
  await cinder.expectVolumeAvailable(volumeName);
  for (const instanceName of instanceNames) {
    await cinder.attachVolume(instanceName, volumeName);
  }
  await cinder.expectVolumeAttachedToInstances(volumeName, instanceNames);
  await captureStep(page, testInfo, 'INT_CON_038-success');
}
