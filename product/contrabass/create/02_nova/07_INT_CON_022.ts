import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import {
  assertContrabassResponse,
  findInstanceRow,
  openRowAction,
  selectTableRow,
} from '../../utils';

export async function attachNovaInterface(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const portName = requireIdsEnv(IDS_KEYS.ADDITIONAL_PORT_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  let row = await findInstanceRow(page, instanceName);
  await openRowAction(page, row, /네트워크 추가|인터페이스 연결|포트 추가/);

  const modal = page.getByRole('dialog').last()
    .or(page.locator('.ant-modal:visible').last());
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await search.fill(portName);
  await search.press('Enter');
  let target = modal.locator('tbody tr').filter({ hasText: portName }).first();
  if (!await target.isVisible().catch(() => false)) {
    await search.fill(networkName);
    await search.press('Enter');
    target = modal.locator('tbody tr').filter({ hasText: networkName }).first();
  }
  await selectTableRow(target);

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/servers\/[^/]+\/interfaces?(?:\?|$)/.test(response.url())
  ), { timeout: 45_000 });
  await modal.getByRole('button', { name: /추가|확인/ }).last().click();
  await assertContrabassResponse(await responsePromise, '인스턴스 보조 인터페이스 연결');
  await expect(modal).toBeHidden({ timeout: 30_000 });

  row = await findInstanceRow(page, instanceName);
  await row.getByRole('link', { name: instanceName, exact: true }).click();
  const tab = page.getByRole('tab', { name: /인터페이스/ }).first();
  await expect(tab).toBeVisible({ timeout: 20_000 });
  await tab.click();
  const interfaceRow = page.locator('tbody tr').filter({ hasText: new RegExp(`${portName}|${subnetName}`) }).first();
  await expect(interfaceRow).toBeVisible({ timeout: 30_000 });
  await captureStep(page, testInfo, 'INT_CON_022-success');
}
