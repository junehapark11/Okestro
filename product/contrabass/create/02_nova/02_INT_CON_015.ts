import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  createNovaInstance,
  findInstanceRow,
  switchProject,
} from '../../utils';

function hostInCidr(cidr: string, host: number): string {
  const [address] = cidr.split('/');
  const octets = address.split('.');
  if (octets.length !== 4) throw new Error(`STATIC 서브넷 CIDR이 올바르지 않습니다: ${cidr}`);
  octets[3] = String(host);
  return octets.join('.');
}

export async function createManualIpNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = generateResourceName('vm-static');
  const fixedIp = hostInCidr(requireIdsEnv(IDS_KEYS.SUBNET_CIDR), 20);
  await switchProject(page, TEST_ENV.projectName);
  await createNovaInstance(page, {
    role: 'STATIC',
    name: instanceName,
    idsKey: IDS_KEYS.MANUAL_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME),
    subnetName: requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME),
    fixedIp,
    enableSnapshotSchedule: true,
  });
  saveIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP, fixedIp);

  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await expect(row).toContainText(fixedIp);
  await captureStep(page, testInfo, 'INT_CON_015-success');
}
