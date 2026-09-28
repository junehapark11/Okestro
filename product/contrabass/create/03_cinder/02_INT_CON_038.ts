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

async function runGuestConsoleStep(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  commands: readonly string[],
  stepName: string,
  waitBeforeOpen = true,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT_CON_038 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  if (waitBeforeOpen) {
    console.log(`[INT_CON_038] ${instanceName} 웹콘솔 진입 전 게스트 부팅 대기 90초`);
    await page.waitForTimeout(90_000);
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword);
    await runGuestConsoleCommands(consolePage, commands);
    await captureStep(consolePage, testInfo, stepName);
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}

export async function createMultiAttachResources(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const settings = CINDER_SETTINGS;
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const data = {
    projectName,
    volumeTypeName: requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME),
    imageName: requireIdsEnv(IDS_KEYS.UPLOADED_IMAGE_NAME),
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
  };
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME,
    IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME,
    IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME,
    IDS_KEYS.CINDER_MULTI_VOLUME_NAME,
  ]);

  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const instanceNames: string[] = [];
  for (const [key, resourceType] of [
    [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, 'inst-multi1'],
    [IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME, 'inst-multi2'],
  ] as const) {
    const instanceName = await createTrackedCinderResource(key, resourceType,
      name => cinder.createInstance({ ...data, name, bootVolumeSizeGiB: settings.bootVolumeSizeGiB }));
    instanceNames.push(instanceName);
  }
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

  const [instanceA, instanceB] = instanceNames;
  await runGuestConsoleStep(page, context, testInfo, instanceA, [
    'mkfs.ext4 -F /dev/vdb',
    'mkdir -p /mnt/mydata',
    'mount /dev/vdb /mnt/mydata',
    "echo 'multiattach testfile success' | tee /mnt/mydata/mat.txt",
    'umount /mnt/mydata',
  ], 'INT_CON_038-01-write');
  await runGuestConsoleStep(page, context, testInfo, instanceB, [
    'mkdir -p /mnt/mydata',
    'mount /dev/vdb /mnt/mydata',
    'cat /mnt/mydata/mat.txt',
  ], 'INT_CON_038-02-read', false);

  await captureStep(page, testInfo, 'INT_CON_038-success');
}
