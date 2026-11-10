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
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import { fillPlaceholder, submitCreateForm, waitForCreateSurface } from '../../ui/form';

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
    const targetProject = TEST_ENV.projectName;
    const targetKeypairName = generateResourceName('pubkey');
    await step(1, 3, '키페어 메뉴 진입', async () => {
      await openContrabassMenuList(page, CONTRABASS_MENU.keypair, targetProject);
    });
    let modal = page.locator('body');
    await step(2, 3, '공개 키 불러오기 폼 입력', async () => {
    await page.getByRole('button', { name: /공개 키 불러오기|Import/ }).click();
    modal = await waitForCreateSurface(page, /공개 키|Import/);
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
    detail({ name: targetKeypairName, project: targetProject });
    });
    await step(3, 3, '공개 키 등록 확인', async () => {
    await submitCreateForm(
      page,
      modal,
      (url, method) => method === 'POST' && /\/compute\/keypairs(?:\?|$)/.test(url),
      `공개 키 ${targetKeypairName} 등록`,
    );
    saveIdsEnv(IDS_KEYS.IMPORTED_KEYPAIR_NAME, targetKeypairName);
    createdResource(IDS_KEYS.IMPORTED_KEYPAIR_NAME, targetKeypairName);
    await findTableRow(page, targetKeypairName);
    await captureStep(page, testInfo, 'INT-CON-012-success');
    });
  } finally {
    if (existsSync(keyPath)) unlinkSync(keyPath);
    if (existsSync(pubKeyPath)) unlinkSync(pubKeyPath);
  }
}
