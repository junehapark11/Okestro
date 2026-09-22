import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { switchProject } from '../../utils';

export async function createQosVolumeResources(page: Page, testInfo: TestInfo): Promise<void> {
  const settings = CINDER_SETTINGS;
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const volumeGroupName = requireIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME);
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
    IDS_KEYS.CINDER_QOS_NAME,
    IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME,
    IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME,
  ]);
  const cinder = new CinderPage(page);
  await switchProject(page, projectName);
  const volumeTypeName = await createTrackedCinderResource(
    IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
    'vt-cinder',
    name => cinder.createMultiAttachVolumeType(name, TEST_ENV.storageBackendName),
  );
  const data = {
    projectName,
    volumeTypeName,
    imageName: requireIdsEnv(IDS_KEYS.UPLOADED_IMAGE_NAME),
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
  };
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);
  await cinder.expectPrerequisiteVolumeGroupAvailable(volumeGroupName);

  const qosName = await createTrackedCinderResource(IDS_KEYS.CINDER_QOS_NAME, 'qos',
    name => cinder.createQosSpec(name));
  await cinder.configureQosMetadata(qosName, {
    read_iops_sec: settings.qosIopsLimit,
    write_iops_sec: settings.qosIopsLimit,
  });
  await cinder.associateQosSpec(data.volumeTypeName, qosName);

  for (const [key, resourceType] of [
    [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, 'inst-multi1'],
    [IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME, 'inst-multi2'],
  ] as const) {
    const instanceName = await createTrackedCinderResource(key, resourceType,
      name => cinder.createInstance({ ...data, name, bootVolumeSizeGiB: settings.bootVolumeSizeGiB }));
    await cinder.expectInstanceRunning(instanceName);
  }
  await cinder.expectQosAssociated(data.volumeTypeName, qosName);
  await captureStep(page, testInfo, 'INT_CON_041-success');
}
