import type { Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import { cleanupTrackedCinderResources, type TrackedCinderCleanupTarget } from '../../support/cinder-data';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { getIdsEnv, IDS_KEYS, requireIdsEnv } from '../../support/env';
import { deleteListResource, type DeleteResourceOptions } from '../../support/delete';

type ResourceKind = 'instance' | 'volume' | 'snapshot' | 'image' | 'qos' | 'volumeType';

const KIND_STEP: Record<ResourceKind, string> = {
  instance: '인스턴스 삭제',
  volume: '볼륨 삭제',
  snapshot: '스냅샷 삭제',
  image: '이미지 삭제',
  qos: 'QoS 삭제',
  volumeType: '볼륨 타입 삭제',
};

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
  const cinder = new CinderPage(page);
  const queue = targets.flatMap(target => {
    const name = getIdsEnv(target.key);
    return name ? [{ target, name }] : [];
  });
  if (queue.length === 0) {
    await step(1, 1, '등록된 Cinder 자원 삭제', async () => {
      detail({ result: '없음' });
    });
    await captureStep(page, testInfo, `${tcId}-delete-success`);
    return;
  }

  const failures: DeleteFailure[] = [];
  for (let index = 0; index < queue.length; index += 1) {
    const { target, name } = queue[index];
    try {
      await step(index + 1, queue.length, KIND_STEP[target.kind], async () => {
        await cleanupTrackedCinderResources([target], async (item, resourceName) => {
          await deleteTrackedResource(page, cinder, item, resourceName);
        });
        detail({ name });
      });
    } catch (error) {
      failures.push({
        name,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }
  if (failures.length === 0) {
    await captureStep(page, testInfo, `${tcId}-delete-success`);
  } else {
    throw deleteFailuresError(failures);
  }
}
