import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { captureListHeaders, fetchNamedRecordsFresh } from '../../support/list-api';
import { CONTRABASS_MENU } from '../../ui/menu';
import { findTableRow } from '../../ui/table';

/** 사전조건 INT-CON-032 정적 경로의 다음 경로(Next hop) 호스트 번호. INT-CON-033이 이 IP의 VM으로 수신을 확인한다. */
const STATIC_ROUTE_HOST = 20;
const NETWORK_LIST_API = '/v1/contrabass/admin/network/networks';
const PORT_LIST_API = '/v1/contrabass/admin/network/ports';
const SERVER_LIST_API = '/v1/contrabass/admin/compute/servers';

type StaticIpPlan = {
  /** 이번 015 VM에 줄 고정 IP */
  fixedIp: string;
  /** .20을 이미 쓰고 있는 이전 VM 이름. .20이 비어 있으면 없음 */
  routeInstanceName?: string;
};

function hostInCidr(cidr: string, host: number): string {
  const [address] = cidr.split('/');
  const octets = address.split('.');
  if (octets.length !== 4) throw new Error(`STATIC 서브넷 CIDR이 올바르지 않습니다: ${cidr}`);
  octets[3] = String(host);
  return octets.join('.');
}

/** 포트의 고정 IP 목록. 응답 필드 이름이 확인되지 않아 흔한 이름을 모두 본다. */
function portIps(port: Record<string, unknown>): string[] {
  const fixedIps = (port.fixedIps ?? port.fixed_ips ?? []) as Array<Record<string, unknown>>;
  if (!Array.isArray(fixedIps)) return [];
  return fixedIps
    .map(fixed => fixed?.ipAddress ?? fixed?.ip_address ?? fixed?.ip)
    .filter((ip): ip is string => typeof ip === 'string' && ip.length > 0);
}

/**
 * STATIC 세그먼트 포트를 조회해 이번 VM의 고정 IP를 고른다.
 * - .20이 비어 있으면 .20
 * - .20을 VM이 쓰고 있으면 빈 IP(.21~), 그 VM 이름은 033 수신 VM으로 돌려준다
 * - .20에 VM 없이 포트만 남아 있으면 033 수신 VM이 없으므로 실패
 */
async function planStaticIp(page: Page, networkName: string, cidr: string): Promise<StaticIpPlan> {
  const capture = () => captureListHeaders(
    page,
    CONTRABASS_MENU.segment.pathPrefix,
    NETWORK_LIST_API,
    TEST_ENV.projectName,
  );
  let headers = await capture();
  const read = async (apiPath: string) => {
    const fetched = await fetchNamedRecordsFresh(page, apiPath, headers, capture);
    headers = fetched.headers;
    return fetched.records;
  };

  const network = (await read(NETWORK_LIST_API)).find(item => item.name === networkName);
  if (!network) throw new Error(`STATIC 세그먼트를 찾지 못했습니다: ${networkName}`);

  const ports = (await read(PORT_LIST_API)).filter(port => port.networkId === network.id);
  const usedIps = new Set(ports.flatMap(portIps));
  console.log(` >> STATIC 세그먼트 ${networkName} 포트 ${ports.length}개, 사용 중 IP: ${[...usedIps].join(', ') || '없음'}`);

  const routeIp = hostInCidr(cidr, STATIC_ROUTE_HOST);
  const holder = ports.find(port => portIps(port).includes(routeIp));
  if (!holder) return { fixedIp: routeIp };

  const isVmPort = String(holder.deviceOwner ?? '').startsWith('compute:');
  const server = isVmPort
    ? (await read(SERVER_LIST_API)).find(item => item.id === holder.deviceId)
    : undefined;
  if (!server?.name) {
    throw new Error(
      `${routeIp}에 VM 없이 포트만 남아 있습니다(포트 ${String(holder.name || holder.id)}, deviceOwner=${String(holder.deviceOwner ?? '')}). `
      + `INT-CON-033 수신 VM이 없으므로 STATIC 세그먼트 상세 > 포트 탭에서 ${routeIp} 포트를 지운 뒤 다시 실행하세요.`,
    );
  }
  for (let host = STATIC_ROUTE_HOST + 1; host <= 254; host += 1) {
    const candidate = hostInCidr(cidr, host);
    if (!usedIps.has(candidate)) return { fixedIp: candidate, routeInstanceName: String(server.name) };
  }
  throw new Error(`STATIC 세그먼트에 빈 IP가 없습니다(${cidr}).`);
}

export async function createManualIpNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = generateResourceName('vm-static');
  const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
  const { row, fixedIp } = await step(1, 2, '인스턴스 생성', async () => {
    const plan = await planStaticIp(page, networkName, requireIdsEnv(IDS_KEYS.SUBNET_CIDR));
    if (plan.routeInstanceName) {
      console.log(
        ` >> 고정 IP .${STATIC_ROUTE_HOST}는 ${plan.routeInstanceName}이(가) 사용 중 → ${plan.fixedIp}로 생성합니다.`
        + ` INT-CON-033은 ${plan.routeInstanceName}으로 정적 경로 수신을 확인합니다.`,
      );
    }
    await createReadyInstance(page, IDS_KEYS.MANUAL_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name: instanceName,
      description: 'BQA Test STATIC Instance',
      networkName,
      network: { mode: 'fixedIp', subnetName: requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME), address: plan.fixedIp },
      enableSnapshotSchedule: true,
    });
    // 033 수신 VM은 항상 이번 회차에 기록한다(.20이 비어 있었으면 이번 VM).
    saveIdsEnv(IDS_KEYS.STATIC_ROUTE_INSTANCE_NAME, plan.routeInstanceName ?? instanceName);
    detail({
      name: instanceName,
      network: networkName,
      ip: plan.fixedIp,
      routeInstance: plan.routeInstanceName ?? instanceName,
    });
    return { row: await findTableRow(page, instanceName), fixedIp: plan.fixedIp };
  });
  saveIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP, fixedIp);

  await step(2, 2, '고정 IP 할당 확인', async () => {
    await expect(row).toContainText(fixedIp);
    detail({ ip: fixedIp });
    await captureStep(page, testInfo, 'INT-CON-015-success');
  });
}
