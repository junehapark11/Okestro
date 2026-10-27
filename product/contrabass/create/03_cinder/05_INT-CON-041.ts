import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { getIdsEnv, IDS_KEYS, requireIdsEnv, saveIdsEnv, selectedImageName, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

/** 개별 시나리오(041만) 실행 여부. */
function isIndividual041Run(): boolean {
  if (process.env.PW_INDIVIDUAL_SCENARIO === '1') return true;
  return process.argv.some(arg => /05_INT-CON-041\.spec\.ts/.test(arg));
}

const FIO_COMMAND = [
  'fio',
  '--filename=/dev/vdb',
  '--direct=1',
  '--bs=4k',
  '--time_based',
  '--runtime=60',
  '--group_reporting',
  '--name=randread',
  '--rw=randread',
  '--numjobs=1',
  '--name=randwrite',
  '--rw=randwrite',
  '--numjobs=1',
].join(' ');

async function runQosFioOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-041 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
      waitForPrompts: true,
    });
    await runGuestConsoleCommands(consolePage, ['lsblk']);
    await runGuestConsoleCommands(consolePage, [FIO_COMMAND]);
    // fio --runtime=60 완료까지 대기 (명령 제출 직후 헬퍼 기본 대기만으로는 부족)
    await consolePage.waitForTimeout(70_000);
    await captureStep(consolePage, testInfo, 'INT-CON-041-01-fio');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

export async function createQosVolumeResources(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const settings = CINDER_SETTINGS;
  const projectName = TEST_ENV.projectName;
  const volumeGroupName = requireIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME);
  const individual = isIndividual041Run();
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
    IDS_KEYS.CINDER_QOS_NAME,
    ...(individual
      ? [IDS_KEYS.CINDER_041_INSTANCE_NAME, IDS_KEYS.CINDER_041_VOLUME_NAME] as const
      : []),
  ]);
  const cinder = new CinderPage(page);
  const stepTotal = individual ? 4 : 3;
  const volumeTypeName = await step(1, stepTotal, 'Cinder 볼륨 타입 생성', async () => {
    const name = await createTrackedCinderResource(
      IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
      'vt-cinder',
      volumeType => cinder.createMultiAttachVolumeType(volumeType, TEST_ENV.storageBackendName),
    );
    detail({ name, backend: TEST_ENV.storageBackendName });
    return name;
  });
  const imageName = await step(2, stepTotal, '이미지와 볼륨 그룹 확인', async () => {
    const image = selectedImageName();
    await cinder.expectPrerequisiteImageAvailable(projectName, image);
    await cinder.expectPrerequisiteVolumeGroupAvailable(volumeGroupName);
    detail({ image, volumeGroup: volumeGroupName });
    return image;
  });

  await step(3, stepTotal, 'QoS 생성 및 볼륨 타입 연결', async () => {
    const qosName = await createTrackedCinderResource(IDS_KEYS.CINDER_QOS_NAME, 'qos',
      name => cinder.createQosSpec(name));
    await cinder.configureQosMetadata(qosName, {
      read_iops_sec: settings.qosIopsLimit,
      write_iops_sec: settings.qosIopsLimit,
    });
    await cinder.associateQosSpec(volumeTypeName, qosName);
    await cinder.expectQosAssociated(volumeTypeName, qosName);
    detail({ name: qosName, volumeType: volumeTypeName, iops: settings.qosIopsLimit });
    if (!individual) await captureStep(page, testInfo, 'INT-CON-041-success');
  });

  if (individual) {
    await step(4, stepTotal, 'QoS 볼륨 연결 및 fio 확인', async () => {
      const bootVolumeTypeName = getIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME)
        ?? volumeTypeName;
      const instanceName = await createTrackedCinderResource(
        IDS_KEYS.CINDER_041_INSTANCE_NAME,
        'inst-qos',
        name => cinder.createInstance({
          projectName,
          name,
          imageName,
          flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
          networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
          volumeTypeName: bootVolumeTypeName,
          bootVolumeSizeGiB: settings.bootVolumeSizeGiB,
        }),
      );
      await cinder.expectInstanceRunning(instanceName);

      const volumeName = await createTrackedCinderResource(
        IDS_KEYS.CINDER_041_VOLUME_NAME,
        'vol-qos',
        name => cinder.createVolume(projectName, {
          name,
          volumeTypeName,
          sizeGiB: settings.bootVolumeSizeGiB,
        }),
      );
      await cinder.expectVolumeAvailable(volumeName);
      await cinder.attachVolume(instanceName, volumeName);
      await cinder.expectInstanceAttachedVolumes(instanceName, [
        { name: volumeName, sizeGiB: settings.bootVolumeSizeGiB },
      ]);
      saveIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES, '1');

      await runQosFioOnConsole(page, context, testInfo, instanceName);
      detail({ instance: instanceName, volume: volumeName });
      await captureStep(page, testInfo, 'INT-CON-041-success');
    });
  }
}
