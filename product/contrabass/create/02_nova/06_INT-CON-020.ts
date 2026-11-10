import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import { openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';
import { findInstanceRow, waitForInstanceFlavor } from '../../support/nova-instance';
import { withContrabassAuthRetry } from '../../support/session-retry';

export async function resizeNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.MIG_FLAVOR_NAME);

  await step(1, 2, '인스턴스 사양 변경 폼 입력', async () => {
    const row = await findInstanceRow(page, instanceName);
    const rowTextBefore = (await row.innerText()).replace(/\s+/g, ' ').trim();
    if (/ERROR|FAILED|오류|실패/i.test(rowTextBefore)) {
      throw new Error(
        `INT-CON-020 | ${instanceName} 사양 변경 전 ERROR 상태입니다: ${rowTextBefore}`,
      );
    }
    await expect(row).toContainText(/ACTIVE|활성/i);
    await expect(row).toContainText(/RUNNING|실행|가동/i);
    await row.scrollIntoViewIfNeeded();
    await openRowAction(page, row, /사양\s*변경|Resize/);

    const modal = await waitForCreateSurface(page, /인스턴스 사양 변경|Resize Instance/i);
    const search = modal.getByPlaceholder(/항목 이름|Please enter|입력|이름/).first();
    await search.fill(flavorName);
    await search.press('Enter');
    const flavorRow = modal.locator('tbody tr').filter({ hasText: flavorName }).first();
    await expect(flavorRow).toBeVisible({ timeout: 20_000 });
    await flavorRow.scrollIntoViewIfNeeded();
    await flavorRow.hover();
    const flavorRadio = flavorRow.getByRole('radio').first();
    await expect(flavorRadio).toBeVisible({ timeout: 10_000 });
    await flavorRadio.check();
    await expect(flavorRadio).toBeChecked();

    await withContrabassAuthRetry(page, async () => {
      const responsePromise = page.waitForResponse(response => (
        response.request().method() === 'POST'
        && /\/compute\/servers\/[^/]+\/action\/resize(?:\?|$)/.test(response.url())
      ), { timeout: 45_000 });
      const submit = modal.getByRole('button', { name: /확인|변경/ }).last();
      await expect(submit).toBeVisible({ timeout: 15_000 });
      await expect(submit).toBeEnabled();
      await submit.scrollIntoViewIfNeeded();
      await submit.hover();
      await submit.click();
      await assertContrabassResponse(await responsePromise, '인스턴스 사양 변경');
    });
    await expect(modal).toBeHidden({ timeout: 30_000 });
    detail({ instance: instanceName, project: TEST_ENV.projectName, flavor: flavorName });
  });

  await step(2, 2, '인스턴스 사양 변경 확인', async () => {
    const resizedRow = await waitForInstanceFlavor(
      page,
      instanceName,
      flavorName,
      10 * 60_000,
    );
    const rowText = await resizedRow.innerText();
    expect(rowText).toContain(flavorName);
    expect(rowText).toMatch(/12\s*Core/i);
    expect(rowText).toMatch(/12(?:\.0)?\s*GiB/i);
    await captureStep(page, testInfo, 'INT-CON-020-success');
  });
}
