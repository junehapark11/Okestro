import { type Page } from '@playwright/test';

import {
  detail,
  resource as logResource,
  step,
} from '../../../../common/logging/contrabass-run-log';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteListResource } from '../../support/delete';

type IdKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

type NovaResource = {
  label: string;
  path: string;
  key: IdKey;
  fallbackName?: () => string | undefined;
  stateKeys?: IdKey[];
};

const INSTANCE_RESOURCES: NovaResource[] = [
  // 복제본(INT-CON-024)은 원본 DHCP VM보다 먼저 지운다. VM만 지우고 볼륨은 건드리지 않는다.
  {
    label: '복제 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.CLONE_INSTANCE_NAME,
  },
  {
    label: '배치 그룹 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.BATCH_INSTANCE_NAMES,
  },
  {
    label: '스냅샷 복원 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.SNAPSHOT_INSTANCE_NAME,
  },
  {
    label: 'DHCP 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.DHCP_INSTANCE_NAME,
  },
  {
    label: 'STATIC 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.MANUAL_INSTANCE_NAME,
    stateKeys: [IDS_KEYS.MANUAL_INSTANCE_IP],
  },
  {
    label: 'NONSTOP 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.NONSTOP_INSTANCE_NAME,
  },
];

const SNAPSHOT_RESOURCES: NovaResource[] = [
  {
    label: '인스턴스 스냅샷 연동 볼륨 스냅샷',
    path: '/contrabass/storage/volume-snapshot',
    key: IDS_KEYS.INSTANCE_VOLUME_SNAPSHOT_NAME,
    fallbackName: () => {
      const snapshotName = getIdsEnv(IDS_KEYS.INSTANCE_SNAPSHOT_NAME);
      return snapshotName ? `snapshot for ${snapshotName}` : undefined;
    },
  },
  {
    label: '스케줄 생성 볼륨 스냅샷',
    path: '/contrabass/storage/volume-snapshot',
    key: IDS_KEYS.SCHEDULED_VOLUME_SNAPSHOT_NAME,
    fallbackName: () => {
      const snapshotName = getIdsEnv(IDS_KEYS.SCHEDULED_INSTANCE_SNAPSHOT_NAME);
      return snapshotName ? `snapshot for ${snapshotName}` : undefined;
    },
  },
  {
    label: '인스턴스 스냅샷',
    path: '/contrabass/compute/instance-snapshot',
    key: IDS_KEYS.INSTANCE_SNAPSHOT_NAME,
  },
  {
    label: '스케줄 생성 인스턴스 스냅샷',
    path: '/contrabass/compute/instance-snapshot',
    key: IDS_KEYS.SCHEDULED_INSTANCE_SNAPSHOT_NAME,
  },
];

const REMAINING_RESOURCES: NovaResource[] = [
  {
    label: 'Anti-Affinity 배치 그룹',
    path: '/contrabass/compute/server-group',
    key: IDS_KEYS.SERVER_GROUP_NAME,
  },
];

function novaResourceType(entry: NovaResource): string {
  if (entry.path.includes('instance-snapshot')) return 'instance_snapshot';
  if (entry.path.includes('volume-snapshot')) return 'volume_snapshot';
  if (entry.path.includes('server-group')) return 'server_group';
  return 'instance';
}

function collectNovaDeleteTargets(resources: NovaResource[]): Array<{ entry: NovaResource; name: string }> {
  const targets: Array<{ entry: NovaResource; name: string }> = [];
  for (const entry of resources) {
    const rawName = getIdsEnv(entry.key) ?? entry.fallbackName?.();
    if (!rawName) continue;
    for (const name of rawName.split(',').map(item => item.trim()).filter(Boolean)) {
      targets.push({ entry, name });
    }
  }
  return targets;
}

export async function deleteNovaResources(page: Page): Promise<void> {
  const resources = [
    ...INSTANCE_RESOURCES,
    ...SNAPSHOT_RESOURCES,
    ...REMAINING_RESOURCES,
  ];
  if (!resources.some(resource => getIdsEnv(resource.key) ?? resource.fallbackName?.())) {
    throw new Error('삭제할 Nova 자원 이름이 ids.env에 없습니다. Nova 생성 시나리오를 먼저 실행하세요.');
  }

  const failures: DeleteFailure[] = [];
  const targets = collectNovaDeleteTargets(resources);
  let stepIndex = 0;

  for (const resource of resources) {
    const rawName = getIdsEnv(resource.key) ?? resource.fallbackName?.();
    if (!rawName) continue;
    const names = rawName.split(',').map(name => name.trim()).filter(Boolean);
    const remainingNames = [...names];
    for (const name of names) {
      stepIndex += 1;
      try {
        await step(
          stepIndex,
          targets.length,
          `${resource.label} 삭제`,
          async () => {
            detail({ name, path: resource.path });
            const deleted = await deleteListResource(page, resource.path, name);
            if (deleted) {
              logResource('DELETED', novaResourceType(resource), name);
            } else {
              detail({ result: '목록에 없음 — 건너뜀' });
              logResource('SKIPPED', novaResourceType(resource), name);
            }
          },
        );
        remainingNames.splice(remainingNames.indexOf(name), 1);
        if (remainingNames.length > 0) {
          saveIdsEnv(resource.key, remainingNames.join(','));
        } else {
          removeIdsEnv(resource.key);
          for (const stateKey of resource.stateKeys ?? []) removeIdsEnv(stateKey);
        }
      } catch (error) {
        failures.push({
          name,
          detail: error instanceof Error ? error.message : String(error),
        });
      }
    }
  }

  if (failures.length) {
    throw deleteFailuresError(failures);
  }
}
