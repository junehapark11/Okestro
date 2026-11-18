import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
  newCinderResourceName,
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
    throw new Error('INT-CON-039 웹콘솔 확인에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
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
  const cinder = new CinderPage(page);
  const instanceName = await step(1, 3, '인스턴스 생성', async () => {
    const name = newCinderResourceName('inst-vol');
    await createReadyInstance(page, IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME, { ...presetInstanceOptions(), name });
    detail({ name, flavor: data.flavorName, network: data.networkName });
    return name;
  });
  const volumes: { name: string; sizeGiB: string }[] = [];
  await step(2, 3, '데이터 볼륨 생성 및 연결', async () => {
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
  await step(3, 3, '웹콘솔 디스크 확인', async () => {
    await captureAttachedVolumesOnConsole(page, context, testInfo, instanceName);
    // 마지막 증적은 인스턴스 상세 > 볼륨 탭에 데이터 볼륨 2개가 IN_USE로 붙은 화면으로 남긴다(인스턴스 목록만 찍히던 문제, 2026-11-17).
    await page.bringToFront();
    await cinder.expectInstanceAttachedVolumes(instanceName, volumes);
    await captureStep(page, testInfo, 'INT-CON-039-success');
  });
}
