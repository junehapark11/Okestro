import type { Page } from '@playwright/test';

import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deletedResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { getIdsEnv, removeIdsEnv, IDS_KEYS } from '../../support/env';
import {
  deleteDetailTabResource,
  deleteListResource,
  type DeleteResourceOptions,
} from '../../support/delete';
import { detachRouterNonHaInterfaces, removeRouterStaticRoute } from '../../support/network';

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

let preconditionDeleteStep = 0;

function deletionTracker(page: Page) {
  const failures: DeleteFailure[] = [];
  const cleanup = async (
    name: string,
    operation: () => Promise<void>,
    envKey?: IdKey,
  ): Promise<boolean> => {
    try {
      await operation();
      return true;
    } catch (error) {
      failures.push({
        name,
        detail: error instanceof Error ? error.message : String(error),
        envKey,
      });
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
    return cleanup(name, async () => {
      try {
        preconditionDeleteStep += 1;
        await step(preconditionDeleteStep, 0, `${label} 삭제`, async () => {
          await deleteListResource(page, path, name, options);
          detail({ name });
        });
        removeKeys(keys);
        deletedResource(keys[0], name);
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        throw new Error(`${label} "${name}": ${message}`);
      }
    }, keys[0]);
  };
  const cleanupDetail = async (
    label: string,
    path: string,
    parentName: string | undefined,
    tabName: RegExp,
    name: string | undefined,
    keys: readonly IdKey[],
    absenceApiPath: string,
  ): Promise<boolean> => {
    if (!parentName || !name) return true;
    return cleanup(name, async () => {
      try {
        preconditionDeleteStep += 1;
        await step(preconditionDeleteStep, 0, `${label} 삭제`, async () => {
          const deleted = await deleteDetailTabResource(page, path, parentName, tabName, name, absenceApiPath);
          detail({ name, result: deleted ? undefined : '목록 API에 없어 삭제 생략' });
        });
        removeKeys(keys);
        deletedResource(keys[0], name);
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        throw new Error(`${label} "${name}": ${message}`);
      }
    }, keys[0]);
  };
  const cleanupStep = async (
    label: string,
    name: string,
    operation: () => Promise<void>,
  ): Promise<boolean> => cleanup(name, async () => {
    preconditionDeleteStep += 1;
    await step(preconditionDeleteStep, 0, label, async () => {
      await operation();
      detail({ router: name });
    });
  });
  const skipForDependency = (
    name: string,
    dependency: string,
    envKey?: IdKey,
  ): void => {
    failures.push({
      name,
      detail: `${dependency} 삭제가 끝나지 않아 앞 단계 실패로 건너뜀`,
      envKey,
    });
  };
  const finish = (): void => {
    if (failures.length) throw deleteFailuresError(failures);
  };
  return { cleanup, cleanupStep, cleanupList, cleanupDetail, skipForDependency, finish };
}

/** INT-CON-032. 정적 경로, 비HA IP 대역, 라우터 순으로 지운다. */
async function deleteRouterResources(page: Page): Promise<boolean> {
  const routerName = getIdsEnv(IDS_KEYS.ROUTER_NAME);
  if (!routerName) return true;
  const { cleanupStep, cleanupList, skipForDependency, finish } = deletionTracker(page);
  const staticRouteDeleted = await cleanupStep('라우터 정적 경로 삭제', routerName, async () => {
    await removeRouterStaticRoute(page, routerName);
  });
  let routerInterfacesDeleted = false;
  if (staticRouteDeleted) {
    routerInterfacesDeleted = await cleanupStep(
      '라우터 IP 대역 해제',
      routerName,
      () => detachRouterNonHaInterfaces(page, routerName),
    );
  } else {
    skipForDependency(routerName, '정적 경로');
  }
  if (routerInterfacesDeleted) {
    await cleanupList('라우터', '/contrabass/network/router', routerName, [IDS_KEYS.ROUTER_NAME]);
  } else {
    skipForDependency(routerName, '라우터 IP 대역');
  }
  finish();
  return !getIdsEnv(IDS_KEYS.ROUTER_NAME);
}

const PORT_LIST_API = '/v1/contrabass/admin/network/ports';
const SUBNET_LIST_API = '/v1/contrabass/admin/network/subnets';

/** INT-CON-006. 라우터가 남아 있으면 세그먼트 삭제를 시도하지 않는다. */
async function deleteNetworkResources(page: Page, routerDeleted: boolean): Promise<void> {
  const { cleanupList, cleanupDetail, skipForDependency, finish } = deletionTracker(page);
  const staticSubnetName = getIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME) ?? getIdsEnv(IDS_KEYS.SUBNET_NAME);
  const staticNetworkName = getIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME) ?? getIdsEnv(IDS_KEYS.SEGMENT_NAME);
  const dhcpNetworkName = getIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  if (!routerDeleted) {
    if (staticNetworkName) skipForDependency(staticNetworkName, '라우터');
    if (dhcpNetworkName) skipForDependency(dhcpNetworkName, '라우터');
    finish();
    return;
  }
  const staticPortDeleted = await cleanupDetail('STATIC 세그먼트 포트', '/contrabass/network/network', staticNetworkName, /포트|Port/, getIdsEnv(IDS_KEYS.STATIC_PORT_NAME), [IDS_KEYS.STATIC_PORT_NAME], PORT_LIST_API);
  const additionalPortDeleted = await cleanupDetail('STATIC 세그먼트 추가 포트', '/contrabass/network/network', staticNetworkName, /포트|Port/, getIdsEnv(IDS_KEYS.ADDITIONAL_PORT_NAME), [IDS_KEYS.ADDITIONAL_PORT_NAME], PORT_LIST_API);
  let staticSubnetDeleted = false;
  if (staticPortDeleted && additionalPortDeleted) {
    staticSubnetDeleted = await cleanupDetail('STATIC 세그먼트 서브넷', '/contrabass/network/network', staticNetworkName, /서브넷|Subnet/, staticSubnetName, [IDS_KEYS.STATIC_SUBNET_NAME, IDS_KEYS.SUBNET_NAME, IDS_KEYS.SUBNET_CIDR], SUBNET_LIST_API);
  } else if (staticSubnetName) {
    skipForDependency(staticSubnetName, 'STATIC 세그먼트 포트');
  }
  if (staticPortDeleted && additionalPortDeleted && staticSubnetDeleted) {
    await cleanupList('STATIC 세그먼트', '/contrabass/network/network', staticNetworkName, [IDS_KEYS.STATIC_NETWORK_NAME, IDS_KEYS.SEGMENT_NAME], { continueWhenRowGone: true });
  } else if (staticNetworkName) {
    skipForDependency(staticNetworkName, 'STATIC 세그먼트 하위 자원');
  }
  const dhcpSubnetDeleted = await cleanupDetail('DHCP 세그먼트 서브넷', '/contrabass/network/network', dhcpNetworkName, /서브넷|Subnet/, getIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME), [IDS_KEYS.DHCP_SUBNET_NAME], SUBNET_LIST_API);
  if (dhcpSubnetDeleted) {
    await cleanupList('DHCP 세그먼트', '/contrabass/network/network', dhcpNetworkName, [IDS_KEYS.DHCP_NETWORK_NAME], { continueWhenRowGone: true });
  } else if (dhcpNetworkName) {
    skipForDependency(dhcpNetworkName, 'DHCP 세그먼트 서브넷');
  }
  finish();
}

/** INT-CON-037. 볼륨 그룹을 지운 뒤에 그룹 타입을 지운다. */
async function deleteVolumeGroupResources(page: Page): Promise<void> {
  const { cleanupList, skipForDependency, finish } = deletionTracker(page);
  const volumeGroupTypeName = getIdsEnv(IDS_KEYS.VOLUME_GROUP_TYPE_NAME);
  const volumeGroupDeleted = await cleanupList(
    '볼륨 그룹',
    '/contrabass/storage/volume-group',
    getIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME),
    [IDS_KEYS.VOLUME_GROUP_NAME],
    {
      confirmationCheckbox: /볼륨 그룹에 포함된 모든 볼륨.*함께 삭제|Delete all volumes.*volume group/i,
      absenceApiPath: '/v1/contrabass/admin/block-storage/volume-groups',
    },
  );
  if (volumeGroupDeleted) {
    await cleanupList('볼륨 그룹 타입', '/contrabass/initialization/volume-group-type', volumeGroupTypeName, [IDS_KEYS.VOLUME_GROUP_TYPE_NAME]);
  } else if (volumeGroupTypeName) {
    skipForDependency(volumeGroupTypeName, '볼륨 그룹');
  }
  finish();
}

async function deleteVolumeTypeResources(page: Page): Promise<void> {
  const { cleanupList, finish } = deletionTracker(page);
  const volumeTypeName = getIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME) ?? getIdsEnv(IDS_KEYS.QA_VOLUME_TYPE_NAME);
  await cleanupList('볼륨 타입', '/contrabass/storage/volume-type', volumeTypeName, [IDS_KEYS.VOLUME_TYPE_NAME, IDS_KEYS.QA_VOLUME_TYPE_NAME]);
  finish();
}

async function deleteSecurityGroupResources(page: Page): Promise<void> {
  const { cleanupList, finish } = deletionTracker(page);
  await cleanupList('보안 그룹', '/contrabass/network/security-group', getIdsEnv(IDS_KEYS.SG_NAME), [IDS_KEYS.SG_NAME]);
  finish();
}

async function deleteKeypairResources(page: Page): Promise<void> {
  const { cleanupList, finish } = deletionTracker(page);
  await cleanupList('키페어', '/contrabass/initialization/key-pair', getIdsEnv(IDS_KEYS.KEYPAIR_NAME), [IDS_KEYS.KEYPAIR_NAME]);
  finish();
}

async function deleteImportedKeypairResources(page: Page): Promise<void> {
  const { cleanupList, finish } = deletionTracker(page);
  await cleanupList('불러온 키페어', '/contrabass/initialization/key-pair', getIdsEnv(IDS_KEYS.IMPORTED_KEYPAIR_NAME), [IDS_KEYS.IMPORTED_KEYPAIR_NAME]);
  finish();
}

async function deleteFlavorResources(page: Page): Promise<void> {
  const { cleanupList, finish } = deletionTracker(page);
  const flavorKeys = [IDS_KEYS.FLAVOR_NAME, IDS_KEYS.MIG_FLAVOR_NAME, IDS_KEYS.RESIZE_FLAVOR_NAME, IDS_KEYS.NONSTOP_FLAVOR_NAME] as const;
  const flavors = new Map<string, IdKey[]>();
  for (const key of flavorKeys) {
    const name = getIdsEnv(key);
    if (name) flavors.set(name, [...(flavors.get(name) ?? []), key]);
  }
  for (const [name, keys] of flavors) {
    await cleanupList('인스턴스 유형', '/contrabass/initialization/flavor', name, keys);
  }
  finish();
}

test.describe('사전조건 생성 자원 UI 삭제', () => {
  test('사전조건 생성 자원 삭제', async ({ page }) => {
    test.setTimeout(30 * 60_000);
    preconditionDeleteStep = 0;
    if (!CLEANUP_KEYS.some(key => getIdsEnv(key))) {
      throw new Error('삭제할 사전조건 자원 이름이 ids.env에 없습니다. 생성 시나리오를 먼저 실행하세요.');
    }

    let routerDeleted = !getIdsEnv(IDS_KEYS.ROUTER_NAME);
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //라우터 삭제
      routerDeleted = await deleteRouterResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //DHCP/STATIC 세그먼트 삭제
      await deleteNetworkResources(page, routerDeleted);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //볼륨 그룹 삭제
      await deleteVolumeGroupResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //볼륨 타입 삭제
      await deleteVolumeTypeResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //보안 그룹 삭제
      await deleteSecurityGroupResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //키페어 삭제
      await deleteKeypairResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //불러온 키페어 삭제
      await deleteImportedKeypairResources(page);
    });
    await runStep('INT-CON-057 | Precondition 삭제', async () => { //인스턴스 유형 삭제
      await deleteFlavorResources(page);
    });
  });
});
