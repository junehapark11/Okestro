import {
  expect,
  type Page,
  type TestInfo,
} from '@playwright/test';
import {
  existsSync,
  mkdirSync,
} from 'node:fs';
import { join } from 'node:path';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  clickListCreate,
  fillPlaceholder,
  findTableRow,
  openContrabassList,
  submitCreateForm,
  switchProject,
  waitForCreateSurface,
} from '../../utils';

export async function createKeypair(
  page: Page,
  testInfo: TestInfo,
  artifactPath: (name: string) => string,
): Promise<void> {
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const targetKeypairName = generateResourceName('key');
  await switchProject(page, targetProject);
  await openContrabassList(page, '/contrabass/initialization/key-pair', targetProject);
  await clickListCreate(page);
  const modal = await waitForCreateSurface(page, /키\s*페어 생성|키\s*타입 생성|Create Key/);
  await fillPlaceholder(modal, /이름을 입력해 주세요/, targetKeypairName);
  const sshOption = modal.getByRole('combobox').first();
  const typeValue = modal.locator('.ant-select-selection-item').first();
  if (!/SSH/i.test((await typeValue.innerText().catch(() => '')).trim())) {
    if (await sshOption.isVisible().catch(() => false)) {
      await sshOption.click();
    } else {
      await modal.locator('.ant-select-selector').first().click();
    }
    await page.getByRole('option', { name: /SSH/ }).first().click();
  }
  await captureStep(page, testInfo, 'keypair_filled_form');

  const downloadPromise = page.waitForEvent('download');
  const [, download] = await Promise.all([
    submitCreateForm(
      page,
      modal,
      (url, method) => method === 'POST' && /\/compute\/keypairs(?:\?|$)/.test(url),
      `키페어 ${targetKeypairName} 생성`,
    ),
    downloadPromise,
  ]);
  saveIdsEnv(IDS_KEYS.KEYPAIR_NAME, targetKeypairName);
  expect(download.suggestedFilename()).toContain('.pem');
  const scratchDir = artifactPath('scratch');
  mkdirSync(scratchDir, { recursive: true });
  const downloadPath = join(scratchDir, download.suggestedFilename());
  await download.saveAs(downloadPath);
  expect(existsSync(downloadPath)).toBe(true);

  await openContrabassList(page, '/contrabass/initialization/key-pair', targetProject);
  const row = await findTableRow(page, targetKeypairName);
  const fingerprintText = (await row.locator('td').nth(3).innerText()).trim();
  expect(fingerprintText.length).toBeGreaterThan(0);
  await captureStep(page, testInfo, 'INT_CON_011-success');
}
