import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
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
} from '../../support/console';

async function captureAttachedVolumesOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-039 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
      waitForPrompts: true,
    });
    await runGuestConsoleCommands(consolePage, ['lsblk']);
    await captureStep(consolePage, testInfo, 'INT-CON-039-01-lsblk');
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
  await step(1, 4, '업로드 이미지 확인', async () => {
    await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);
    detail({ project: data.projectName, image: data.imageName });
  });

  const instanceName = await step(2, 4, '인스턴스 생성', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME, 'inst-vol',
      instance => cinder.createInstance({ ...data, name: instance, bootVolumeSizeGiB: settings.bootVolumeSizeGiB }));
    await cinder.expectInstanceRunning(name);
    detail({ name, flavor: data.flavorName, network: data.networkName });
    return name;
  });
  await step(3, 4, '데이터 볼륨 생성 및 연결', async () => {
    const volumes: { name: string; sizeGiB: string }[] = [];
    for (const [key, resourceType] of [
      [IDS_KEYS.CINDER_DATA_VOLUME_1_NAME, 'vol-data1'],
      [IDS_KEYS.CINDER_DATA_VOLUME_2_NAME, 'vol-data2'],
    ] as const) {
      const volumeName = await createTrackedCinderResource(key, resourceType,
        name => cinder.createVolume(data.projectName, {
          name,
          sizeGiB: settings.bootVolumeSizeGiB,
          nameAndSizeOnly: true,
        }));
      volumes.push({ name: volumeName, sizeGiB: settings.bootVolumeSizeGiB });
    }
    await cinder.expectVolumesAvailable(volumes.map(volume => volume.name));
    for (const volume of volumes) {
      await cinder.attachVolume(instanceName, volume.name);
    }
    await cinder.expectInstanceAttachedVolumes(instanceName, volumes);
    detail({ instance: instanceName, volumes: volumes.map(volume => volume.name).join(', ') });
  });
  await step(4, 4, '웹콘솔 디스크 확인', async () => {
    await captureAttachedVolumesOnConsole(page, context, testInfo, instanceName);
    await captureStep(page, testInfo, 'INT-CON-039-success');
  });
}
