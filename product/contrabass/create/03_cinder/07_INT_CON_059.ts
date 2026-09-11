import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { IDS_KEYS } from '../../support/env';
import { switchProject } from '../../utils';

export async function createInstanceFromVolumeImage(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME, IDS_KEYS.CINDER_059_IMAGE_NAME, IDS_KEYS.CINDER_059_INSTANCE_NAME,
  ]);
  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const volumeName = await createTrackedCinderResource(IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME, 'vol-image',
    name => cinder.createVolume(data.projectName, {
      name, imageName: data.imageName, volumeTypeName: data.volumeTypeName, sizeGiB: settings.standaloneSizeGiB,
    }));
  await cinder.expectVolumeAvailable(volumeName);
  let createdImageId: string | undefined;
  const imageName = await createTrackedCinderResource(IDS_KEYS.CINDER_059_IMAGE_NAME, 'img-vol',
    async name => {
      createdImageId = await cinder.createImageFromVolume(volumeName, name);
    });
  if (!createdImageId) throw new Error(`${imageName} 생성 응답의 이미지 ID가 없습니다.`);
  await cinder.expectImageActive(data.projectName, imageName, createdImageId);
  const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_059_INSTANCE_NAME, 'inst-image',
    name => cinder.createInstance({ ...data, name, imageName, bootVolumeSizeGiB: settings.standaloneSizeGiB }));
  await cinder.expectInstanceRunning(instanceName);
  await captureStep(page, testInfo, 'INT-CON-059-success');
}
