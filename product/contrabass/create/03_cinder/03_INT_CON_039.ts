import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
  switchProject,
} from '../../utils';

async function captureAttachedVolumesOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT_CON_039 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword);
    await runGuestConsoleCommands(consolePage, ['lsblk']);
    await captureStep(consolePage, testInfo, 'INT_CON_039-01-lsblk');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}

export async function createMultipleAttachedVolumes(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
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
    volumes.push({ name: volumeName, sizeGiB: settings.bootVolumeSizeGiB });
  }
  for (const volume of volumes) {
    await cinder.expectVolumeAvailable(volume.name);
  }
  for (const volume of volumes) {
    await cinder.attachVolume(instanceName, volume.name);
  }
  await cinder.expectInstanceAttachedVolumes(instanceName, volumes);
  await captureAttachedVolumesOnConsole(page, context, testInfo, instanceName);
  await captureStep(page, testInfo, 'INT_CON_039-success');
}
