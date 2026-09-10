import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { generateResourceName, IDS_KEYS, saveIdsEnv } from '../../support/env';
import {
  clickListCreate,
  findTableRow,
  openContrabassList,
  submitCreateForm,
  waitForCreateSurface,
} from '../../utils';

export async function createAntiAffinityServerGroup(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  await openContrabassList(page, '/contrabass/compute/server-group');
  await clickListCreate(page);
  const modal = await waitForCreateSurface(page, /배치 그룹 생성|서버 그룹 생성|Create/);
  const name = generateResourceName('sg-batch');
  const input = modal.getByLabel(/이름/).first()
    .or(modal.getByPlaceholder(/이름/).first());
  await expect(input).toBeVisible({ timeout: 10_000 });
  await input.fill(name);
  const policy = modal.getByRole('radio', { name: /Anti-Affinity/i }).first();
  await expect(policy).toBeVisible({ timeout: 10_000 });
  await policy.check();
  await expect(policy).toBeChecked();
  await submitCreateForm(
    page,
    modal,
    (url, method) => method === 'POST' && /\/compute\/server-groups(?:\?|$)/.test(url),
    'Anti-Affinity 배치 그룹 생성',
  );
  saveIdsEnv(IDS_KEYS.SERVER_GROUP_NAME, name);
  await openContrabassList(page, '/contrabass/compute/server-group');
  const row = await findTableRow(page, name);
  await expect(row).toContainText(/Anti-Affinity/i);
  await captureStep(page, testInfo, 'INT_CON_027-success');
}
