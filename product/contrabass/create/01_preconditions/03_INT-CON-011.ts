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
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import {
  clickListCreate,
  fillPlaceholder,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';

export async function createKeypair(
  page: Page,
  testInfo: TestInfo,
  artifactPath: (name: string) => string,
): Promise<void> {
  const targetProject = TEST_ENV.projectName;
  const targetKeypairName = generateResourceName('key');
  await step(1, 3, '키페어 메뉴 진입', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.keypair, targetProject);
    await clickListCreate(page);
  });
  let modal = page.locator('body');
  await step(2, 3, '키페어 생성 폼 입력', async () => {
  modal = await waitForCreateSurface(page, /키\s*페어 생성|키\s*타입 생성|Create Key/);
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
  detail({ name: targetKeypairName, project: targetProject, type: 'SSH' });
  });

  await step(3, 3, '키페어 생성 및 목록 확인', async () => {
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
  createdResource(IDS_KEYS.KEYPAIR_NAME, targetKeypairName);
  expect(download.suggestedFilename()).toContain('.pem');
  const scratchDir = artifactPath('scratch');
  mkdirSync(scratchDir, { recursive: true });
  const downloadPath = join(scratchDir, download.suggestedFilename());
  await download.saveAs(downloadPath);
  expect(existsSync(downloadPath)).toBe(true);

  const row = await findTableRow(page, targetKeypairName);
  const fingerprintText = (await row.locator('td').nth(3).innerText()).trim();
  expect(fingerprintText.length).toBeGreaterThan(0);
  await captureStep(page, testInfo, 'INT-CON-011-success');
  });
}
