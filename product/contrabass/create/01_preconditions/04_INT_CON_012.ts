import {
  type Page,
  type TestInfo,
} from '@playwright/test';
import { execSync } from 'node:child_process';
import {
  existsSync,
  mkdirSync,
  readFileSync,
  unlinkSync,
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
  fillPlaceholder,
  findTableRow,
  openContrabassList,
  submitCreateForm,
  switchProject,
  waitForCreateSurface,
} from '../../utils';

export async function importPublicKey(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const scratchDir = join('/tmp', 'contrabass-playwright-keypair');
  const keyPath = join(scratchDir, 'id_ed25519_test');
  const pubKeyPath = `${keyPath}.pub`;
  mkdirSync(scratchDir, { recursive: true });
  if (existsSync(keyPath)) unlinkSync(keyPath);
  if (existsSync(pubKeyPath)) unlinkSync(pubKeyPath);
  execSync(`ssh-keygen -t ed25519 -N "" -f "${keyPath}"`);

  try {
    const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
    const targetKeypairName = generateResourceName('pubkey');
    await switchProject(page, targetProject);
    await openContrabassList(page, '/contrabass/initialization/key-pair', targetProject);
    await page.getByRole('button', { name: /공개 키 불러오기|Import/ }).click();
    const modal = await waitForCreateSurface(page, /공개 키|Import/);
    await fillPlaceholder(modal, /이름/, targetKeypairName);
    const fileInput = modal.locator('input[type="file"]');
    let supplied = false;
    if (await fileInput.count() > 0) {
      await fileInput.setInputFiles(pubKeyPath);
      supplied = true;
    }
    const textarea = modal.getByPlaceholder(/공개 키/).first();
    if (await textarea.isVisible().catch(() => false)) {
      if (!(await textarea.inputValue()).trim()) {
        await textarea.fill(readFileSync(pubKeyPath, 'utf8').trim());
      }
      supplied = true;
    }
    if (!supplied) throw new Error('공개 키 파일 또는 입력란을 찾지 못했습니다.');
    await submitCreateForm(
      page,
      modal,
      (url, method) => method === 'POST' && /\/compute\/keypairs(?:\?|$)/.test(url),
      `공개 키 ${targetKeypairName} 등록`,
    );
    saveIdsEnv(IDS_KEYS.IMPORTED_KEYPAIR_NAME, targetKeypairName);
    await openContrabassList(page, '/contrabass/initialization/key-pair', targetProject);
    await findTableRow(page, targetKeypairName);
    await captureStep(page, testInfo, 'INT_CON_012-success');
  } finally {
    if (existsSync(keyPath)) unlinkSync(keyPath);
    if (existsSync(pubKeyPath)) unlinkSync(pubKeyPath);
  }
}
