import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { getIdsEnv, IDS_KEYS, requireIdsEnv } from '../../support/env';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { selectDropdownOption, waitForCreateSurface } from '../../ui/form';
import { findInstanceRow } from '../../support/nova-instance';

export async function attachNovaInterface(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  const portName = getIdsEnv(IDS_KEYS.ADDITIONAL_PORT_NAME)
    ?? requireIdsEnv(IDS_KEYS.STATIC_PORT_NAME);
  const row = await findInstanceRow(page, instanceName);
  const detailLink = row.getByRole('link', { name: instanceName, exact: true }).first();
  await expect(detailLink).toBeVisible({ timeout: 20_000 });
  await Promise.all([
    page.waitForURL(/\/contrabass\/compute\/instance\/[^/?]+(?:\?.*)?$/),
    detailLink.click(),
  ]);

  const interfaceTab = page.getByRole('tab', { name: /인터페이스|Interface/i }).first();
  await expect(interfaceTab).toBeVisible({ timeout: 20_000 });
  await interfaceTab.click();
  await waitForContrabassListReady(page).catch(() => undefined);

  const attachedRow = page
    .locator('tbody tr')
    .filter({ hasText: portName })
    .first();
  const alreadyAttached = await attachedRow
    .waitFor({ state: 'visible', timeout: 10_000 })
    .then(() => true)
    .catch(() => false);
  if (alreadyAttached) {
    await captureStep(page, testInfo, 'INT-CON-022-success');
    return;
  }

  const connect = page.getByRole('button', {
    name: /^연결$|인터페이스 연결|Attach(?: Interface)?/i,
  }).first();
  await expect(connect).toBeVisible({ timeout: 15_000 });
  await expect(connect).toBeEnabled();
  await connect.scrollIntoViewIfNeeded();
  await connect.hover();
  await connect.click();

  const modal = await waitForCreateSurface(
    page,
    /인터페이스 연결|네트워크 인터페이스 연결|포트 연결|Attach Interface/i,
  );
  const segmentField = modal
    .locator('.ant-form-item, .form-item')
    .filter({ hasText: /세그먼트|Segment/i })
    .first();
  const segmentSelect = segmentField.locator('.ant-select').first();
  await selectDropdownOption(
    segmentSelect,
    new RegExp(`^${networkName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`),
  );

  const portSpecify = modal.locator('.ant-segmented-item-label, .ant-segmented-item')
    .filter({ hasText: /^포트 지정$/ })
    .first();
  await expect(portSpecify).toBeVisible({ timeout: 10_000 });
  await portSpecify.click();

  const portSelect = modal.locator('.ant-select').nth(1);
  await expect(portSelect).toBeVisible({ timeout: 10_000 });
  await selectDropdownOption(
    portSelect,
    new RegExp(`^${portName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`),
  );

  const responsePromise = page.waitForResponse(response => (
    ['POST', 'PUT'].includes(response.request().method())
    && /\/compute\/servers\/[^/]+\//.test(response.url())
    && /interface/i.test(response.url())
  ), { timeout: 45_000 });
  const submit = modal.getByRole('button', { name: /연결|추가|확인/ }).last();
  await expect(submit).toBeVisible({ timeout: 15_000 });
  await expect(submit).toBeEnabled();
  await submit.scrollIntoViewIfNeeded();
  await submit.hover();
  await submit.click();
  await assertContrabassResponse(await responsePromise, '인스턴스 보조 인터페이스 연결');
  await expect(modal).toBeHidden({ timeout: 30_000 });

  await interfaceTab.click();
  const interfaceRow = page
    .locator('tbody tr')
    .filter({ hasText: new RegExp(`${networkName}|${subnetName}|${portName}`) })
    .first();
  await expect(interfaceRow).toBeVisible({ timeout: 30_000 });
  await captureStep(page, testInfo, 'INT-CON-022-success');
}
