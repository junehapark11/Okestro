import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import { createNovaInstanceSteps } from './nova-ui';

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
  const row = await createNovaInstanceSteps(page, {
    role: 'STATIC',
    name: instanceName,
    description: 'BQA Test STATIC Instance',
    idsKey: IDS_KEYS.MANUAL_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME),
    subnetName: requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME),
    fixedIp,
    enableSnapshotSchedule: true,
  }, { form: 1, active: 2, total: 3 });
  saveIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP, fixedIp);

  await step(3, 3, '고정 IP 할당 확인', async () => {
    await expect(row).toContainText(fixedIp);
    detail({ ip: fixedIp });
    await captureStep(page, testInfo, 'INT-CON-015-success');
  });
}
