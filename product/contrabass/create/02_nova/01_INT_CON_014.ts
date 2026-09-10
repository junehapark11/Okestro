import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  getIdsEnv,
  IDS_KEYS,
  requireIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  createNovaInstance,
  findInstanceRow,
  switchProject,
} from '../../utils';

export async function createDhcpNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const savedInstanceName = getIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const instanceName = savedInstanceName || generateResourceName('vm-dhcp');
  await switchProject(page, TEST_ENV.projectName);
  if (!savedInstanceName) {
    await createNovaInstance(page, {
      role: 'DHCP',
      name: instanceName,
      idsKey: IDS_KEYS.DHCP_INSTANCE_NAME,
      flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
      networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
      toggleKeypairName: requireIdsEnv(IDS_KEYS.KEYPAIR_NAME),
      verifySecurityGuide: true,
    });
  }

  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await expect(row).toContainText(/172\.16\.0\./);
  await row.getByRole('link', { name: instanceName, exact: true }).click();
  const securityTab = page.getByRole('tab', { name: /보안 그룹/ }).first();
  await expect(securityTab).toBeVisible({ timeout: 20_000 });
  await securityTab.click();
  await expect(page.getByText(
    /(?:인스턴스 생성 시,\s*)?인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
  ).first()).toBeVisible();
  await captureStep(page, testInfo, 'INT_CON_014-success');
}
