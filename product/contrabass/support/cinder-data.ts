import {
  detail,
  resource,
  step,
  type ResourceAction,
} from '../../../common/log/contrabass-run-log';
import { deleteFailuresError, type DeleteFailure } from './delete-failure';
import { generateResourceName, getIdsEnv, IDS_KEYS, removeIdsEnv, requireIdsEnv, saveIdsEnv, selectedImageName, TEST_ENV } from './env';
const CINDER_RESOURCE_NAME_MAX_LENGTH = 30;

export function assertValidCinderResourceName(name: string): void {
  if (name.length < 2 || name.length > CINDER_RESOURCE_NAME_MAX_LENGTH) {
    throw new Error(`[Cinder 자원명 오류] "${name}" (${name.length}자): 이름은 2~${CINDER_RESOURCE_NAME_MAX_LENGTH}자여야 합니다. TEST_RESOURCE_PREFIX를 확인하세요.`);
  }
}

export type CinderResourceKey = Extract<
  typeof IDS_KEYS[keyof typeof IDS_KEYS],
  `PW_CINDER_${string}`
>;

const CINDER_DELETE_META: Partial<Record<CinderResourceKey, { label: string; path: string }>> = {
  [IDS_KEYS.CINDER_059_INSTANCE_NAME]: {
    label: '생성 이미지 인스턴스',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_059_IMAGE_NAME]: {
    label: '볼륨 기반 이미지',
    path: '/contrabass/initialization/image',
  },
  [IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME]: {
    label: '이미지 기반 볼륨',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME]: {
    label: '스냅샷 복원 볼륨',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_058_SNAPSHOT_NAME]: {
    label: '볼륨 스냅샷',
    path: '/contrabass/storage/volume-snapshot',
  },
  [IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME]: {
    label: '스냅샷 원본 볼륨',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_041_INSTANCE_NAME]: {
    label: 'QoS 연동 인스턴스',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_041_VOLUME_NAME]: {
    label: 'QoS 연동 볼륨',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_QOS_NAME]: {
    label: 'QoS Specs',
    path: '/contrabass/storage/volume-type',
  },
  [IDS_KEYS.CINDER_VOLUME_TYPE_NAME]: {
    label: 'Cinder 볼륨 타입',
    path: '/contrabass/storage/volume-type',
  },
  [IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME]: {
    label: '루트 스냅샷 복원 인스턴스',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME]: {
    label: '루트 볼륨 스냅샷',
    path: '/contrabass/storage/volume-snapshot',
  },
  [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME]: {
    label: '데이터 볼륨 연동 인스턴스',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_DATA_VOLUME_1_NAME]: {
    label: '데이터 볼륨 1',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_DATA_VOLUME_2_NAME]: {
    label: '데이터 볼륨 2',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME]: {
    label: 'Multiattach 인스턴스 1',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME]: {
    label: 'Multiattach 인스턴스 2',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_MULTI_VOLUME_NAME]: {
    label: 'Multiattach 볼륨',
    path: '/contrabass/storage/volume',
  },
  [IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME]: {
    label: 'Multiattach 볼륨 타입',
    path: '/contrabass/storage/volume-type',
  },
  [IDS_KEYS.CINDER_017_INSTANCE_NAME]: {
    label: '부팅 볼륨 인스턴스',
    path: '/contrabass/compute/instance',
  },
  [IDS_KEYS.CINDER_017_VOLUME_NAME]: {
    label: '부팅 볼륨',
    path: '/contrabass/storage/volume',
  },
};

const CINDER_LOG_TYPE: Partial<Record<CinderResourceKey, string>> = {
  [IDS_KEYS.CINDER_VOLUME_TYPE_NAME]: 'volume_type',
  [IDS_KEYS.CINDER_QOS_NAME]: 'qos',
  [IDS_KEYS.CINDER_041_INSTANCE_NAME]: 'instance',
  [IDS_KEYS.CINDER_041_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME]: 'instance',
  [IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME]: 'instance',
  [IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME]: 'volume_type',
  [IDS_KEYS.CINDER_MULTI_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME]: 'instance',
  [IDS_KEYS.CINDER_DATA_VOLUME_1_NAME]: 'volume',
  [IDS_KEYS.CINDER_DATA_VOLUME_2_NAME]: 'volume',
  [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME]: 'snapshot',
  [IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME]: 'instance',
  [IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_058_SNAPSHOT_NAME]: 'snapshot',
  [IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_059_IMAGE_NAME]: 'image',
  [IDS_KEYS.CINDER_059_INSTANCE_NAME]: 'instance',
  [IDS_KEYS.CINDER_017_VOLUME_NAME]: 'volume',
  [IDS_KEYS.CINDER_017_INSTANCE_NAME]: 'instance',
};

export function logCinderResource(
  action: ResourceAction,
  key: CinderResourceKey,
  name: string,
): void {
  const type = CINDER_LOG_TYPE[key];
  if (!type) return;
  resource(action, type, name);
}

/** 원본 Cinder TC에서 사용하는 공통 입력값. */
export const CINDER_SETTINGS = {
  bootVolumeSizeGiB: '10',
  multiAttachSizeGiB: '20',
  standaloneSizeGiB: '12',
  extendedSizeGiB: '20',
  qosIopsLimit: '100',
} as const;

export function cinderVolumePrerequisites() {
  return {
    projectName: TEST_ENV.projectName,
    // 041보다 앞선 TC·공통 경로는 preconditions 볼륨 타입을 사용한다.
    volumeTypeName: requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME),
  };
}

export function cinderInstancePrerequisites() {
  return {
    ...cinderVolumePrerequisites(),
    imageName: selectedImageName(),
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
  };
}

export function assertCinderResourcesClean(keys: readonly CinderResourceKey[]): void {
  const remaining = keys.filter(key => getIdsEnv(key));
  if (remaining.length > 0) {
    throw new Error(
      `[Cinder] 이전 실행 자원이 남아 있습니다: ${remaining.join(', ')}. `
      + 'delete/03_cinder를 실행한 뒤 다시 생성하세요. 기존 자원명은 덮어쓰지 않습니다.',
    );
  }
}

/** preconditions와 동일하게 생성이 확인된 자원 이름만 ids.env에 기록한다. */
export async function createTrackedCinderResource(
  key: CinderResourceKey,
  resourceType: string,
  create: (name: string) => Promise<void>,
): Promise<string> {
  assertCinderResourcesClean([key]);
  const name = generateResourceName(resourceType);
  assertValidCinderResourceName(name);
  await create(name);
  saveIdsEnv(key, name);
  logCinderResource('CREATED', key, name);
  return name;
}

export type TrackedCinderCleanupTarget = {
  key: CinderResourceKey;
  dependsOn?: readonly CinderResourceKey[];
};

export async function cleanupTrackedCinderResources<Target extends TrackedCinderCleanupTarget>(
  targets: readonly Target[],
  remove: (target: Target, name: string) => Promise<boolean>,
): Promise<void> {
  const failures: DeleteFailure[] = [];
  const pending = targets.filter(target => getIdsEnv(target.key));
  let stepIndex = 0;

  for (const target of targets) {
    const name = getIdsEnv(target.key);
    if (!name) continue;
    const meta = CINDER_DELETE_META[target.key];
    const stepLabel = meta?.label ?? target.key;
    const stepPath = meta?.path;

    try {
      const remaining = target.dependsOn?.filter(key => getIdsEnv(key)) ?? [];
      if (remaining.length > 0) {
        throw new Error(`${name} 삭제 전에 다음 자원 삭제가 필요합니다: ${remaining.join(', ')}`);
      }

      stepIndex += 1;
      await step(
        stepIndex,
        pending.length,
        `${stepLabel} 삭제`,
        async () => {
          detail({ name, path: stepPath });
          const deleted = await remove(target, name);
          if (deleted) {
            logCinderResource('DELETED', target.key, name);
          } else {
            detail({ result: '목록에 없음 — 건너뜀' });
            logCinderResource('SKIPPED', target.key, name);
          }
        },
      );
      removeIdsEnv(target.key);
    } catch (error) {
      failures.push({
        name,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }
  if (failures.length > 0) {
    throw deleteFailuresError(failures);
  }
}
