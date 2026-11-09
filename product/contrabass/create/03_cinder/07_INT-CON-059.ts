import type { Page, TestInfo } from '@playwright/test';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { findTableRow } from '../../ui/table';
import { IDS_KEYS } from '../../support/env';
import { captureImageApiHeaders, waitForImageApiActive } from '../../support/image';

export async function createInstanceFromVolumeImage(page: Page, testInfo: TestInfo): Promise<void> {
  const data = cinderInstancePrerequisites();
  const settings = CINDER_SETTINGS;
  const cinder = new CinderPage(page);
  const listHeaders = await step(1, 4, '업로드 이미지 확인', async () => {
    await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);
    // 이미지 업로드(INT-CON-004)와 동일하게, 볼륨 작업 전에 목록 API 헤더를 확보한다.
    const headers = await captureImageApiHeaders(page, data.projectName);
    detail({ project: data.projectName, image: data.imageName });
    return headers;
  });

  const volumeName = await step(2, 4, '이미지 기반 볼륨 생성', async () => {
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME, 'vol-image',
      volume => cinder.createVolume(data.projectName, {
        name: volume, imageName: data.imageName, volumeTypeName: data.volumeTypeName, sizeGiB: settings.standaloneSizeGiB,
      }));
    await cinder.expectVolumeAvailable(name);
    detail({ name, image: data.imageName, sizeGiB: settings.standaloneSizeGiB });
    return name;
  });
  const imageName = await step(3, 4, '볼륨으로 이미지 생성', async () => {
    let createdImageId: string | undefined;
    const name = await createTrackedCinderResource(IDS_KEYS.CINDER_059_IMAGE_NAME, 'img-vol',
      async image => {
        createdImageId = await cinder.createImageFromVolume(volumeName, image);
      });
    if (!createdImageId) throw new Error(`${name} 생성 응답의 이미지 ID가 없습니다.`);
    await waitForImageApiActive(page, listHeaders, createdImageId, name);
    detail({ name, volume: volumeName });
    return name;
  });
  await step(4, 4, '생성 이미지로 인스턴스 생성', async () => {
    const instanceName = await createTrackedCinderResource(IDS_KEYS.CINDER_059_INSTANCE_NAME, 'inst-image',
      name => cinder.createInstance({ ...data, name, imageName, bootVolumeSizeGiB: settings.standaloneSizeGiB }));
    await waitForInstancesReadyByApi(page, [instanceName], data.projectName);
    detail({ name: instanceName, image: imageName });
    await findTableRow(page, instanceName);
    await captureStep(page, testInfo, 'INT-CON-059-success');
  });
}
