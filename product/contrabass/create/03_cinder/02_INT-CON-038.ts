import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, selectedImageName, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

async function runGuestConsoleStep(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  commands: readonly string[],
  stepName: string,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-038 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
      waitForPrompts: true,
    });
    await runGuestConsoleCommands(consolePage, commands, undefined, { chain: true });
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
  const projectName = TEST_ENV.projectName;
  const data = {
    projectName,
    volumeTypeName: requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME),
    imageName: selectedImageName(),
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
  await step(1, 5, '업로드 이미지 확인', async () => {
    await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);
    detail({ project: data.projectName, image: data.imageName });
  });

  const instanceNames = await step(2, 5, '인스턴스 2대 생성', async () => {
    const names: string[] = [];
    for (const [key, resourceType] of [
      [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, 'inst-multi1'],
      [IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME, 'inst-multi2'],
    ] as const) {
      const instanceName = await createTrackedCinderResource(key, resourceType,
        name => cinder.createInstance({ ...data, name, bootVolumeSizeGiB: settings.bootVolumeSizeGiB }));
      names.push(instanceName);
    }
    await cinder.expectInstancesRunning(names);
    detail({ instances: names.join(', ') });
    return names;
  });

  const volumeName = await step(3, 5, 'Multiattach 볼륨 생성 및 연결', async () => {
    const volumeTypeName = await createTrackedCinderResource(
      IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME,
      'vt-ma',
      name => cinder.createMultiAttachVolumeType(name, TEST_ENV.storageBackendName),
    );
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_MULTI_VOLUME_NAME, 'vol-multi',
      volume => cinder.createVolume(data.projectName, {
        name: volume,
        volumeTypeName,
        sizeGiB: settings.multiAttachSizeGiB,
      }));
    await cinder.expectVolumeAvailable(name);
    for (const instanceName of instanceNames) {
      await cinder.attachVolume(instanceName, name);
    }
    await cinder.expectVolumeAttachedToInstances(name, instanceNames);
    detail({ name, type: volumeTypeName, sizeGiB: settings.multiAttachSizeGiB });
    return name;
  });

  const [instanceA, instanceB] = instanceNames;
  await step(4, 5, '첫 인스턴스에서 데이터 작성', async () => {
    await runGuestConsoleStep(page, context, testInfo, instanceA, [
      'mkfs.ext4 -F /dev/vdb',
      'mkdir -p /mnt/mydata',
      'mount /dev/vdb /mnt/mydata',
      "echo 'multiattach testfile success' | tee /mnt/mydata/mat.txt",
      'umount /mnt/mydata',
    ], 'INT-CON-038-01-write');
    detail({ instance: instanceA, volume: volumeName });
  });
  await step(5, 5, '둘째 인스턴스에서 데이터 확인', async () => {
    await runGuestConsoleStep(page, context, testInfo, instanceB, [
      'mkdir -p /mnt/mydata',
      'mount /dev/vdb /mnt/mydata',
      'cat /mnt/mydata/mat.txt',
    ], 'INT-CON-038-02-read');
    detail({ instance: instanceB, volume: volumeName });
    await captureStep(page, testInfo, 'INT-CON-038-success');
  });
}
