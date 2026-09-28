import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
  switchProject,
} from '../../utils';

async function captureBootVolumeOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  stepName: string,
  login: boolean,
): Promise<void> {
  if (login && (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword)) {
    throw new Error('INT-CON-017 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(
    page,
    context,
    instanceName,
    undefined,
    login,
  );
  try {
    if (login) {
      await loginGuestConsole(consolePage, TEST_ENV.guestUsername!, TEST_ENV.guestPassword!);
    }
    await runGuestConsoleCommands(consolePage, ['lsblk']);
    await captureStep(consolePage, testInfo, stepName);
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}

export async function extendInstanceBootVolume(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const data = {
    projectName: requireIdsEnv(IDS_KEYS.PROJECT_NAME),
    volumeTypeName: requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME),
    imageName: requireIdsEnv(IDS_KEYS.UPLOADED_IMAGE_NAME),
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
  };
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
  await captureBootVolumeOnConsole(page, context, testInfo, instanceName, 'INT-CON-017-01-lsblk', true);
  await cinder.extendVolume(volumeName, settings.extendedSizeGiB);
  await cinder.expectInstanceAttachedVolumes(instanceName, [{ name: volumeName, sizeGiB: settings.extendedSizeGiB }]);
  await captureBootVolumeOnConsole(page, context, testInfo, instanceName, 'INT-CON-017-02-lsblk', false);
  await captureStep(page, testInfo, 'INT-CON-017-success');
}
