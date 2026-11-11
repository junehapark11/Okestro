import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import {
  CINDER_SETTINGS,
  createTrackedCinderResource,
  newCinderResourceName,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, selectedImageName, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

export async function extendInstanceBootVolume(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const data = {
    projectName: TEST_ENV.projectName,
    volumeTypeName: requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME),
    imageName: selectedImageName(),
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
  };
  const settings = CINDER_SETTINGS;
  const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  const portName = requireIdsEnv(IDS_KEYS.STATIC_PORT_NAME);
  const cinder = new CinderPage(page);
  const volumeName = await step(1, 3, '부팅 볼륨 생성', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_017_VOLUME_NAME, 'vol-boot',
      volume => cinder.createVolume(data.projectName, {
        name: volume,
        imageName: data.imageName,
        volumeTypeName: data.volumeTypeName,
        sizeGiB: settings.bootVolumeSizeGiB,
      }));
    await cinder.expectBootableVolumeAvailable(name);
    detail({ name, sizeGiB: settings.bootVolumeSizeGiB, type: data.volumeTypeName });
    return name;
  });
  const instanceName = await step(2, 3, '부팅 볼륨 인스턴스 생성', async () => {
    const name = newCinderResourceName('inst-boot');
    await createReadyInstance(page, IDS_KEYS.CINDER_017_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name,
      source: { kind: 'bootableVolume', name: volumeName },
      networkName,
      network: { mode: 'port', subnetName, portName },
    });
    await cinder.expectInstanceAttachedVolumes(name, [{ name: volumeName, sizeGiB: settings.bootVolumeSizeGiB }]);
    detail({ name, volume: volumeName, network: networkName, port: portName });
    return name;
  });
  await step(3, 3, '웹콘솔 확인 및 볼륨 확장', async () => {
    if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
      throw new Error('INT-CON-017 웹콘솔 확인에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
    }
    const consolePage = await openInstanceWebConsole(page, context, instanceName);
    try {
      await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
        waitForPrompts: true,
      });
      await runGuestConsoleCommands(consolePage, ['lsblk']);
      await captureStep(consolePage, testInfo, 'INT-CON-017-01-lsblk');
      await page.bringToFront();
      await cinder.extendVolume(volumeName, settings.extendedSizeGiB);
      await cinder.expectInstanceAttachedVolumes(instanceName, [{ name: volumeName, sizeGiB: settings.extendedSizeGiB }]);
      await consolePage.bringToFront();
      await runGuestConsoleCommands(consolePage, ['lsblk']);
      await captureStep(consolePage, testInfo, 'INT-CON-017-02-lsblk');
    } finally {
      await consolePage.close().catch(() => undefined);
    }
    detail({ volume: volumeName, sizeGiB: settings.extendedSizeGiB });
    await captureStep(page, testInfo, 'INT-CON-017-success');
  });
}
