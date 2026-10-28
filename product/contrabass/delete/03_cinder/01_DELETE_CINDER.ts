import { type Page } from '@playwright/test';

import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import {
  cleanupTrackedCinderResources,
  type CinderResourceKey,
  type TrackedCinderCleanupTarget,
} from '../../support/cinder-data';
import { deleteListResource, type DeleteResourceOptions } from '../../support/delete';
import { getIdsEnv, IDS_KEYS, removeIdsEnv, requireIdsEnv } from '../../support/env';

type ResourceKind = 'instance' | 'volume' | 'snapshot' | 'image' | 'qos' | 'volumeType';

type CinderCleanupTarget = TrackedCinderCleanupTarget & {
  kind: ResourceKind;
};

const DELETE_OPTIONS: Record<Exclude<ResourceKind, 'qos'>, DeleteResourceOptions> = {
  volumeType: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes/volume-type',
    expectedSuccessCount: 1,
  },
  instance: {
    confirmationCheckbox: /부트 볼륨.*함께 삭제|Delete.*boot volume/i,
    responsePath: '/v1/contrabass/admin/compute/servers',
    expectedSuccessCount: 1,
    timeout: 15 * 60_000,
  },
  volume: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes',
    expectedSuccessCount: 1,
    timeout: 15 * 60_000,
  },
  snapshot: {
    responsePath: '/v1/contrabass/admin/block-storage/volumes/snapshots',
    expectedSuccessCount: 1,
    timeout: 5 * 60_000,
  },
  image: {},
};

function cinderTargets(): CinderCleanupTarget[] {
  const targets: CinderCleanupTarget[] = [
    { key: IDS_KEYS.CINDER_059_INSTANCE_NAME, kind: 'instance' },
    {
      key: IDS_KEYS.CINDER_059_IMAGE_NAME,
      kind: 'image',
      dependsOn: [IDS_KEYS.CINDER_059_INSTANCE_NAME],
    },
    {
      key: IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_059_IMAGE_NAME],
    },
    { key: IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME, kind: 'volume' },
    {
      key: IDS_KEYS.CINDER_058_SNAPSHOT_NAME,
      kind: 'snapshot',
      dependsOn: [IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME],
    },
    {
      key: IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_058_SNAPSHOT_NAME],
    },
  ];

  if (getIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES) === '1') {
    targets.push(
      { key: IDS_KEYS.CINDER_041_INSTANCE_NAME, kind: 'instance' },
      {
        key: IDS_KEYS.CINDER_041_VOLUME_NAME,
        kind: 'volume',
        dependsOn: [IDS_KEYS.CINDER_041_INSTANCE_NAME],
      },
    );
  }
  targets.push(
    {
      key: IDS_KEYS.CINDER_QOS_NAME,
      kind: 'qos',
      dependsOn: [IDS_KEYS.CINDER_041_VOLUME_NAME],
    },
    {
      key: IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
      kind: 'volumeType',
      dependsOn: [IDS_KEYS.CINDER_QOS_NAME, IDS_KEYS.CINDER_041_VOLUME_NAME],
    },
    { key: IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME, kind: 'instance' },
    {
      key: IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME,
      kind: 'snapshot',
      dependsOn: [IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME],
    },
  );
  if (getIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE) === '1') {
    targets.push({
      key: IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME,
      kind: 'instance',
      dependsOn: [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME],
    });
  }
  targets.push(
    {
      key: IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME,
      kind: 'instance',
      dependsOn: [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME],
    },
    {
      key: IDS_KEYS.CINDER_DATA_VOLUME_1_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME],
    },
    {
      key: IDS_KEYS.CINDER_DATA_VOLUME_2_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME],
    },
    { key: IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME, kind: 'instance' },
    {
      key: IDS_KEYS.CINDER_MULTI_VOLUME_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME],
    },
    {
      key: IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME,
      kind: 'volumeType',
      dependsOn: [IDS_KEYS.CINDER_MULTI_VOLUME_NAME],
    },
    { key: IDS_KEYS.CINDER_017_INSTANCE_NAME, kind: 'instance' },
    {
      key: IDS_KEYS.CINDER_017_VOLUME_NAME,
      kind: 'volume',
      dependsOn: [IDS_KEYS.CINDER_017_INSTANCE_NAME],
    },
  );
  return targets;
}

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
    return;
  }
  if (target.kind === 'volume') await cinder.expectVolumesDeletable([name]);
  await deleteListResource(
    page,
    CINDER_PATHS[target.kind],
    name,
    DELETE_OPTIONS[target.kind],
  );
}

function hasCinderResource(targets: readonly CinderCleanupTarget[]): boolean {
  return targets.some(target => getIdsEnv(target.key));
}

export async function deleteCinderResources(page: Page): Promise<void> {
  const targets = cinderTargets();
  if (!hasCinderResource(targets)) {
    throw new Error('삭제할 Cinder 자원 이름이 ids.env에 없습니다. Cinder 생성 시나리오를 먼저 실행하세요.');
  }

  const cinder = new CinderPage(page);
  const unique = new Map<CinderResourceKey, CinderCleanupTarget>();
  for (const target of targets) {
    if (!unique.has(target.key)) unique.set(target.key, target);
  }
  await cleanupTrackedCinderResources([...unique.values()], async (item, resourceName) => {
    await deleteTrackedResource(page, cinder, item, resourceName);
  });

  if (!getIdsEnv(IDS_KEYS.CINDER_041_INSTANCE_NAME) && !getIdsEnv(IDS_KEYS.CINDER_041_VOLUME_NAME)) {
    removeIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES);
  }
  if (!getIdsEnv(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME)) {
    removeIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE);
  }
}
