import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
} from '../../support/env';
import { createNovaInstanceSteps } from './nova-ui';

export async function createDhcpNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = generateResourceName('vm-dhcp');
  const row = await createNovaInstanceSteps(page, {
    role: 'DHCP',
    name: instanceName,
    description: 'BQA Test DHCP Instance',
    idsKey: IDS_KEYS.DHCP_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    toggleKeypairName: requireIdsEnv(IDS_KEYS.KEYPAIR_NAME),
    verifySecurityGuide: true,
  }, { form: 1, active: 2, total: 4 });

  await step(3, 4, 'DHCP IP 할당 확인', async () => {
    await expect(row).toContainText(/172\.16\.0\./);
    const ip = (await row.innerText()).match(/172\.16\.0\.\d+/)?.[0];
    detail({ ip });
  });

  await step(4, 4, '보안 그룹 안내 문구 확인', async () => {
    await row.getByRole('link', { name: instanceName, exact: true }).click();
    const securityTab = page.getByRole('tab', { name: /보안 그룹/ }).first();
    await expect(securityTab).toBeVisible({ timeout: 20_000 });
    await securityTab.click();
    await expect(page.getByText(
      /(?:인스턴스 생성 시,\s*)?인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
    ).first()).toBeVisible();
    await captureStep(page, testInfo, 'INT-CON-014-success');
  });
}
