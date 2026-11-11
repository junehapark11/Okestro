import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { findTableRow } from '../../ui/table';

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
  const row = await step(1, 2, '인스턴스 생성', async () => {
    const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
    await createReadyInstance(page, IDS_KEYS.MANUAL_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name: instanceName,
      description: 'BQA Test STATIC Instance',
      networkName,
      network: { mode: 'fixedIp', subnetName: requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME), address: fixedIp },
      enableSnapshotSchedule: true,
    });
    detail({ name: instanceName, network: networkName, ip: fixedIp });
    return findTableRow(page, instanceName);
  });
  saveIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP, fixedIp);

  await step(2, 2, '고정 IP 할당 확인', async () => {
    await expect(row).toContainText(fixedIp);
    detail({ ip: fixedIp });
    await captureStep(page, testInfo, 'INT-CON-015-success');
  });
}
