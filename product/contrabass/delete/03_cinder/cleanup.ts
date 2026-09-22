import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import { cleanupTrackedCinderResources, type TrackedCinderCleanupTarget } from '../../support/cinder-data';
import { getIdsEnv, IDS_KEYS, requireIdsEnv } from '../../support/env';
import { deleteListResource, switchProject, type DeleteResourceOptions } from '../../utils';

type ResourceKind = 'instance' | 'volume' | 'snapshot' | 'image' | 'qos' | 'volumeType';

export type CinderCleanupTarget = TrackedCinderCleanupTarget & {
  kind: ResourceKind;
};

const DELETE_OPTIONS: Record<Exclude<ResourceKind, 'qos'>, DeleteResourceOptions> = {
  volumeType: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes/volume-type', expectedSuccessCount: 1,
  },
  instance: {
    confirmationCheckbox: /부트 볼륨.*함께 삭제|Delete.*boot volume/i,
    responsePath: '/v1/contrabass/admin/compute/servers', expectedSuccessCount: 1,
    timeout: 15 * 60_000,
  },
  volume: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes', expectedSuccessCount: 1,
    timeout: 15 * 60_000,
  },
  snapshot: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes/snapshots', expectedSuccessCount: 1,
    timeout: 5 * 60_000,
  },
  image: {},
};

async function deleteTrackedResource(
  page: Page,
  cinder: CinderPage,
  target: CinderCleanupTarget,
  name: string,
): Promise<void> {
  if (target.kind === 'qos') {
    const volumeTypeName = getIdsEnv(IDS_KEYS.CINDER_VOLUME_TYPE_NAME)
      ?? requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
    await cinder.disassociateQosSpec(volumeTypeName, name);
    await cinder.deleteQosSpec(name);
  } else {
    if (target.kind === 'volume') await cinder.expectVolumesDeletable([name]);
    await deleteListResource(
      page,
      CINDER_PATHS[target.kind],
      name,
      DELETE_OPTIONS[target.kind],
    );
  }
}

/** 실패한 자원과 종속 자원은 보존하고, 다른 삭제 대상의 정리는 계속한다. */
export async function cleanupCinderResources(
  page: Page,
  testInfo: TestInfo,
  tcId: string,
  targets: readonly CinderCleanupTarget[],
): Promise<void> {
  await switchProject(page, requireIdsEnv(IDS_KEYS.PROJECT_NAME));
  const cinder = new CinderPage(page);
  await cleanupTrackedCinderResources(targets, (target, name) => deleteTrackedResource(page, cinder, target, name));
  await captureStep(page, testInfo, `${tcId}-delete-success`);
}
