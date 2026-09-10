import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import {
  assertContrabassResponse,
  findInstanceRow,
  openRowAction,
  selectTableRow,
  waitForInstanceStatus,
} from '../../utils';

export async function resizeNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.MIG_FLAVOR_NAME);
  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /사양\s*변경|Resize/);

  const modal = page.getByRole('dialog').last()
    .or(page.locator('.ant-modal:visible').last());
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력|이름/).first();
  await search.fill(flavorName);
  await search.press('Enter');
  await selectTableRow(modal.locator('tbody tr').filter({ hasText: flavorName }).first());

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/servers\/[^/]+\/action\/resize(?:\?|$)/.test(response.url())
  ), { timeout: 45_000 });
  await modal.getByRole('button', { name: /확인|변경/ }).last().click();
  await assertContrabassResponse(await responsePromise, '인스턴스 사양 변경');
  await expect(modal).toBeHidden({ timeout: 30_000 });

  const rowText = await waitForInstanceStatus(
    page,
    instanceName,
    new RegExp(`ACTIVE|활성`),
    10 * 60_000,
  );
  expect(rowText).toContain(flavorName);
  expect(rowText).toMatch(/12\s*Core/i);
  expect(rowText).toMatch(/12(?:\.0)?\s*GiB/i);
  await captureStep(page, testInfo, 'INT_CON_020-success');
}
