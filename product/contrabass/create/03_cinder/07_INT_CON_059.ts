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
import {
  captureImageApiHeaders,
  refreshAndFindActiveImage,
  switchProject,
  waitForImageApiActive,
} from '../../utils';

export async function createInstanceFromVolumeImage(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  assertCinderResourcesClean([
    IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME, IDS_KEYS.CINDER_059_IMAGE_NAME, IDS_KEYS.CINDER_059_INSTANCE_NAME,
  ]);
  const cinder = new CinderPage(page);
  await switchProject(page, data.projectName);
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  // 이미지 업로드(INT_CON_004)와 동일하게, 볼륨 작업 전에 목록 API 헤더를 확보한다.
  const listHeaders = await captureImageApiHeaders(page, data.projectName);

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
  await waitForImageApiActive(page, listHeaders, createdImageId, imageName);
  await refreshAndFindActiveImage(page, data.projectName, imageName);
  const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_059_INSTANCE_NAME, 'inst-image',
    name => cinder.createInstance({ ...data, name, imageName, bootVolumeSizeGiB: settings.standaloneSizeGiB }));
  await cinder.expectInstanceRunning(instanceName);
  await captureStep(page, testInfo, 'INT-CON-059-success');
}
