import type { Page } from '@playwright/test';

import { test, expect } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { ContrabassApi, extractId } from '../../support/contrabass-api';
import { getIdsEnv, removeIdsEnv, requireIdsEnv, IDS_KEYS } from '../../support/env';
import {
  deleteDetailTabResource,
  deleteListResource,
  detachRouterNonHaInterfaces,
  switchProject,
  waitForContrabassReady,
  type DeleteResourceOptions,
} from '../../utils';

type IdKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

const CLEANUP_KEYS: IdKey[] = [
  IDS_KEYS.VOLUME_GROUP_NAME,
  IDS_KEYS.VOLUME_GROUP_TYPE_NAME,
  IDS_KEYS.KEYPAIR_NAME,
  IDS_KEYS.IMPORTED_KEYPAIR_NAME,
  IDS_KEYS.FLAVOR_NAME,
  IDS_KEYS.MIG_FLAVOR_NAME,
  IDS_KEYS.NONSTOP_FLAVOR_NAME,
  IDS_KEYS.RESIZE_FLAVOR_NAME,
  IDS_KEYS.STATIC_PORT_NAME,
  IDS_KEYS.ADDITIONAL_PORT_NAME,
  IDS_KEYS.ROUTER_NAME,
  IDS_KEYS.DHCP_SUBNET_NAME,
  IDS_KEYS.STATIC_SUBNET_NAME,
  IDS_KEYS.DHCP_NETWORK_NAME,
  IDS_KEYS.STATIC_NETWORK_NAME,
  IDS_KEYS.SEGMENT_NAME,
  IDS_KEYS.SUBNET_NAME,
  IDS_KEYS.SUBNET_CIDR,
  IDS_KEYS.SG_NAME,
  IDS_KEYS.VOLUME_TYPE_NAME,
  IDS_KEYS.QA_VOLUME_TYPE_NAME,
];

function removeKeys(keys: readonly IdKey[]): void {
  keys.forEach(removeIdsEnv);
}

async function deletePreconditionResources(page: Page): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  if (!CLEANUP_KEYS.some(key => getIdsEnv(key))) {
    throw new Error('삭제할 사전조건 자원 이름이 ids.env에 없습니다. 생성 시나리오를 먼저 실행하세요.');
  }

  await switchProject(page, projectName);
  const failures: string[] = [];
  const cleanup = async (label: string, operation: () => Promise<void>): Promise<boolean> => {
    try {
      await operation();
      return true;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      failures.push(`${label}: ${message}`);
      return false;
    }
  };
  const cleanupList = async (
    label: string,
    path: string,
    name: string | undefined,
    keys: readonly IdKey[],
    options: DeleteResourceOptions = {},
  ): Promise<boolean> => {
    if (!name) return true;
    return cleanup(`${label} "${name}"`, async () => {
      await deleteListResource(page, path, name, options);
      removeKeys(keys);
    });
  };
  const cleanupDetail = async (
    label: string,
    path: string,
    parentName: string | undefined,
    tabName: RegExp,
    name: string | undefined,
    keys: readonly IdKey[],
  ): Promise<boolean> => {
    if (!parentName || !name) return true;
    return cleanup(`${label} "${name}"`, async () => {
      await deleteDetailTabResource(page, path, parentName, tabName, name);
      removeKeys(keys);
    });
  };
  const skipForDependency = async (label: string, dependency: string): Promise<void> => {
    const message = `${dependency} 삭제 실패로 ${label} 삭제를 건너뜁니다.`;
    failures.push(`${label}: ${message}`);
  };

  // 1. 현재 사전조건에는 라우터 정적 경로 생성 항목이 없어 생략한다.
  // 2. 라우터 IP 대역에서 HA 서브넷을 제외한 포트만 해제한다.
  const routerName = getIdsEnv(IDS_KEYS.ROUTER_NAME);
  const staticSubnetName = getIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME) ?? getIdsEnv(IDS_KEYS.SUBNET_NAME);
  let routerInterfacesDeleted = true;
  if (routerName) {
    routerInterfacesDeleted = await cleanup(`라우터 "${routerName}" 비HA IP 대역 해제`, () => (
      detachRouterNonHaInterfaces(page, routerName)
    ));
  }

  // 3. 라우터 삭제
  let routerDeleted = !routerName;
  if (routerInterfacesDeleted) {
    routerDeleted = await cleanupList(
      '라우터',
      '/contrabass/network/router',
      routerName,
      [IDS_KEYS.ROUTER_NAME],
    );
  } else if (routerName) {
    await skipForDependency(`라우터 "${routerName}"`, '라우터 IP 대역');
  }
  if (routerName && !routerDeleted) {
    throw new Error(
      `라우터 "${routerName}" 삭제에 실패했습니다. 이후 단계는 실행하지 않습니다.\n- ${failures.join('\n- ')}`,
    );
  }
  // 4~5. STATIC 세그먼트 포트 제거 후 세그먼트 삭제
  const staticNetworkName = getIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME) ?? getIdsEnv(IDS_KEYS.SEGMENT_NAME);
  const dhcpNetworkName = getIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  if (routerDeleted) {
    const staticPortDeleted = await cleanupDetail('STATIC 세그먼트 포트', '/contrabass/network/network', staticNetworkName, /포트|Port/, getIdsEnv(IDS_KEYS.STATIC_PORT_NAME), [IDS_KEYS.STATIC_PORT_NAME]);
    const additionalPortDeleted = await cleanupDetail('STATIC 세그먼트 추가 포트', '/contrabass/network/network', staticNetworkName, /포트|Port/, getIdsEnv(IDS_KEYS.ADDITIONAL_PORT_NAME), [IDS_KEYS.ADDITIONAL_PORT_NAME]);
    const staticSubnetDeleted = await cleanupDetail('STATIC 세그먼트 서브넷', '/contrabass/network/network', staticNetworkName, /서브넷|Subnet/, staticSubnetName, [IDS_KEYS.STATIC_SUBNET_NAME, IDS_KEYS.SUBNET_NAME, IDS_KEYS.SUBNET_CIDR]);
    if (staticPortDeleted && additionalPortDeleted && staticSubnetDeleted) {
      await cleanupList('STATIC 세그먼트', '/contrabass/network/network', staticNetworkName, [IDS_KEYS.STATIC_NETWORK_NAME, IDS_KEYS.SEGMENT_NAME]);
    } else if (staticNetworkName) {
      await skipForDependency(`STATIC 세그먼트 "${staticNetworkName}"`, 'STATIC 세그먼트 하위 자원');
    }

    // 6. DHCP 세그먼트 삭제
    const dhcpSubnetDeleted = await cleanupDetail('DHCP 세그먼트 서브넷', '/contrabass/network/network', dhcpNetworkName, /서브넷|Subnet/, getIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME), [IDS_KEYS.DHCP_SUBNET_NAME]);
    if (dhcpSubnetDeleted) {
      await cleanupList('DHCP 세그먼트', '/contrabass/network/network', dhcpNetworkName, [IDS_KEYS.DHCP_NETWORK_NAME]);
    } else if (dhcpNetworkName) {
      await skipForDependency(`DHCP 세그먼트 "${dhcpNetworkName}"`, 'DHCP 세그먼트 서브넷');
    }
  } else {
    if (staticNetworkName) {
      await skipForDependency(`STATIC 세그먼트 "${staticNetworkName}"`, '라우터');
    }
    if (dhcpNetworkName) {
      await skipForDependency(`DHCP 세그먼트 "${dhcpNetworkName}"`, '라우터');
    }
  }

  // 7~8. 해당 그룹 타입을 참조하는 모든 볼륨 그룹을 UI로 삭제한 후 그룹 타입 삭제
  const volumeGroupTypeName = getIdsEnv(IDS_KEYS.VOLUME_GROUP_TYPE_NAME);
  const volumeGroupNames = new Set<string>();
  const trackedVolumeGroupName = getIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME);
  if (trackedVolumeGroupName) volumeGroupNames.add(trackedVolumeGroupName);
  let volumeGroupsDiscovered = true;
  if (volumeGroupTypeName) {
    volumeGroupsDiscovered = await cleanup(`볼륨 그룹 타입 "${volumeGroupTypeName}" 의존성 조회`, async () => {
      await page.goto('/contrabass/storage/volume-group', { waitUntil: 'domcontentloaded' });
      await waitForContrabassReady(page, projectName);
      const api = await ContrabassApi.fromPage(page);
      const groupType = await api.findByName('/block-storage/volume-group-types', volumeGroupTypeName);
      const groupTypeId = extractId(groupType, volumeGroupTypeName);
      const groups = await api.findAllByField(
        '/block-storage/volume-groups',
        ['groupType', 'groupTypeId', 'volumeGroupTypeId'],
        groupTypeId,
      );
      for (const group of groups) {
        if (typeof group.name === 'string' && group.name) volumeGroupNames.add(group.name);
      }
    });
  }
  let volumeGroupsDeleted = volumeGroupsDiscovered;
  for (const name of volumeGroupNames) {
    const deleted = await cleanupList(
      '볼륨 그룹',
      '/contrabass/storage/volume-group',
      name,
      name === trackedVolumeGroupName ? [IDS_KEYS.VOLUME_GROUP_NAME] : [],
      {
        confirmationCheckbox: /볼륨 그룹에 포함된 모든 볼륨.*함께 삭제|Delete all volumes.*volume group/i,
      },
    );
    volumeGroupsDeleted = deleted && volumeGroupsDeleted;
  }
  if (volumeGroupsDeleted) {
    removeIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME);
    await cleanupList('볼륨 그룹 타입', '/contrabass/initialization/volume-group-type', volumeGroupTypeName, [IDS_KEYS.VOLUME_GROUP_TYPE_NAME]);
  } else if (volumeGroupTypeName) {
    await skipForDependency(`볼륨 그룹 타입 "${volumeGroupTypeName}"`, '볼륨 그룹');
  }

  // 9. 볼륨 타입 삭제
  const volumeTypeName = getIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME) ?? getIdsEnv(IDS_KEYS.QA_VOLUME_TYPE_NAME);
  await cleanupList('볼륨 타입', '/contrabass/storage/volume-type', volumeTypeName, [IDS_KEYS.VOLUME_TYPE_NAME, IDS_KEYS.QA_VOLUME_TYPE_NAME]);

  // 10. 보안 그룹 삭제
  await cleanupList('보안 그룹', '/contrabass/network/security-group', getIdsEnv(IDS_KEYS.SG_NAME), [IDS_KEYS.SG_NAME]);

  // 11. 키페어 삭제
  await cleanupList('키페어', '/contrabass/initialization/key-pair', getIdsEnv(IDS_KEYS.KEYPAIR_NAME), [IDS_KEYS.KEYPAIR_NAME]);
  await cleanupList('불러온 키페어', '/contrabass/initialization/key-pair', getIdsEnv(IDS_KEYS.IMPORTED_KEYPAIR_NAME), [IDS_KEYS.IMPORTED_KEYPAIR_NAME]);

  // 12. 인스턴스 유형 삭제
  const flavorKeys = [IDS_KEYS.FLAVOR_NAME, IDS_KEYS.MIG_FLAVOR_NAME, IDS_KEYS.RESIZE_FLAVOR_NAME, IDS_KEYS.NONSTOP_FLAVOR_NAME] as const;
  const flavors = new Map<string, IdKey[]>();
  for (const key of flavorKeys) {
    const name = getIdsEnv(key);
    if (name) flavors.set(name, [...(flavors.get(name) ?? []), key]);
  }
  for (const [name, keys] of flavors) {
    await cleanupList('인스턴스 유형', '/contrabass/initialization/flavor', name, keys);
  }

  expect(getIdsEnv(IDS_KEYS.PROJECT_NAME)).toBe(projectName);
  if (failures.length) {
    throw new Error(`사전조건 UI 삭제 ${failures.length}건이 실패했습니다. 실패한 자원 키는 ids.env에 유지됩니다.\n- ${failures.join('\n- ')}`);
  }
}

test.describe('사전조건 생성 자원 UI 삭제', () => {
  test('ids.env 자원을 의존성 역순으로 삭제하고 프로젝트는 보존', async ({ page }) => {
    test.setTimeout(30 * 60_000);
    await runStep(
      'DELETE_PRECONDITION | 사전조건 생성 자원 UI 삭제 및 프로젝트 보존',
      async () => {
        await deletePreconditionResources(page);
      },
    );
  });
});
