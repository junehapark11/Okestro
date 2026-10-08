import { expect, type Page } from '@playwright/test';

import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import { deleteListResource, switchProject } from '../../utils';

type IdKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

type NovaResource = {
  label: string;
  path: string;
  key: IdKey;
  fallbackName?: () => string | undefined;
  stateKeys?: IdKey[];
};

const INSTANCE_RESOURCES: NovaResource[] = [
  {
    label: '배치 그룹 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.BATCH_INSTANCE_NAMES,
  },
  {
    label: '다중 마이그레이션 인스턴스',
    path: '/contrabass/compute/instance',
    key: IDS_KEYS.MIGRATION_INSTANCE_NAMES,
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

export async function deleteNovaResources(page: Page): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const resources = [
    ...INSTANCE_RESOURCES,
    ...SNAPSHOT_RESOURCES,
    ...REMAINING_RESOURCES,
  ];
  if (!resources.some(resource => getIdsEnv(resource.key) ?? resource.fallbackName?.())) {
    throw new Error('삭제할 Nova 자원 이름이 ids.env에 없습니다. Nova 생성 시나리오를 먼저 실행하세요.');
  }

  await switchProject(page, projectName);
  const failures: string[] = [];
  for (const resource of resources) {
    const rawName = getIdsEnv(resource.key) ?? resource.fallbackName?.();
    if (!rawName) continue;
    const names = rawName.split(',').map(name => name.trim()).filter(Boolean);
    const remainingNames = [...names];
    for (const name of names) {
      try {
        await deleteListResource(page, resource.path, name);
        remainingNames.splice(remainingNames.indexOf(name), 1);
        if (remainingNames.length > 0) {
          saveIdsEnv(resource.key, remainingNames.join(','));
        } else {
          removeIdsEnv(resource.key);
          for (const stateKey of resource.stateKeys ?? []) removeIdsEnv(stateKey);
        }
      } catch (error) {
        failures.push(
          `${resource.label} "${name}": ${error instanceof Error ? error.message : String(error)}`,
        );
      }
    }
  }

  expect(getIdsEnv(IDS_KEYS.PROJECT_NAME)).toBe(projectName);
  if (failures.length) {
    throw new Error(
      `Nova UI 삭제 ${failures.length}건이 실패했습니다. 실패한 자원 키는 ids.env에 유지됩니다.\n- ${failures.join('\n- ')}`,
    );
  }
}
