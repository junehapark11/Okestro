import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/log/contrabass-run-log';
import { selectedImageName, TEST_ENV } from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';

const REQUIRED_METADATA = [
  ['hw_qemu_guest_agent', 'yes'],
  ['hw_require_fsfreeze', 'yes'],
] as const;

async function metadataSurface(page: Page): Promise<Locator> {
  const dialog = page.getByRole('dialog')
    .filter({ hasText: /메타데이터 관리|Metadata Management/i })
    .last();
  const heading = page.getByRole('heading', { name: /^메타데이터 관리$|^Metadata Management$/i }).first();

  await expect.poll(async () => (
    await dialog.isVisible().catch(() => false)
    || await heading.isVisible().catch(() => false)
  ), {
    timeout: 20_000,
    message: '메타데이터 관리 화면이 열리지 않았습니다.',
  }).toBe(true);

  if (await dialog.isVisible().catch(() => false)) {
    return dialog;
  }

  const surface = heading.locator('xpath=ancestor::*[.//table][1]');
  await expect(surface).toBeVisible();
  return surface;
}

async function metadataRows(surface: Locator): Promise<Locator> {
  const table = surface
    .locator('.ant-table')
    .filter({ hasText: /Key[\s\S]*Value/i })
    .first();
  await expect(table).toBeVisible({ timeout: 15_000 });
  return table.locator('tbody tr:has(input)');
}

async function addMetadataRow(surface: Locator): Promise<void> {
  const button = surface.getByRole('button', { name: /필드 추가|Add Field/i }).first();
  if (await button.isVisible().catch(() => false)) {
    await button.click();
    return;
  }

  const link = surface.getByRole('link', { name: /필드 추가|Add Field/i }).first();
  if (await link.isVisible().catch(() => false)) {
    await link.click();
    return;
  }

  const text = surface.getByText(/필드 추가|Add Field/i).first();
  await expect(text).toBeVisible({ timeout: 10_000 });
  await text.click();
}

async function findMetadataRow(
  surface: Locator,
  key: string,
): Promise<Locator | undefined> {
  const rows = await metadataRows(surface);
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    const inputs = row.locator('input');
    if (await inputs.count() >= 2 && await inputs.nth(0).inputValue() === key) {
      return row;
    }
  }
  return undefined;
}

async function metadataKeySignature(surface: Locator): Promise<string> {
  const rows = await metadataRows(surface);
  const keys: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    keys.push((await rows.nth(index).locator('input').first().inputValue()).trim());
  }
  return keys.join('\n');
}

async function findMetadataRowWhenReady(
  surface: Locator,
  key: string,
): Promise<Locator | undefined> {
  let found: Locator | undefined;
  let previous: string | undefined;
  let stableSince = 0;
  await expect.poll(async () => {
    if (await surface.locator('.ant-spin-spinning').count() > 0) {
      previous = undefined;
      stableSince = 0;
      return false;
    }
    found = await findMetadataRow(surface, key);
    if (found) return true;
    const signature = await metadataKeySignature(surface);
    const now = Date.now();
    if (signature !== previous) {
      previous = signature;
      stableSince = now;
      return false;
    }
    return now - stableSince >= 1_500;
  }, {
    timeout: 8_000,
    intervals: [300, 500, 1_000],
    message: `${key} 메타데이터 행을 확인하지 못했습니다`,
  }).toBe(true);
  return found;
}

async function findEmptyMetadataRow(surface: Locator): Promise<Locator | undefined> {
  const rows = await metadataRows(surface);
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    const inputs = row.locator('input');
    if (await inputs.count() >= 2 && !(await inputs.nth(0).inputValue()).trim()) {
      return row;
    }
  }
  return undefined;
}

async function setRequiredMetadata(surface: Locator): Promise<boolean> {
  let changed = false;
  for (const [key, value] of REQUIRED_METADATA) {
    let row = await findMetadataRowWhenReady(surface, key);
    if (!row) {
      row = await findEmptyMetadataRow(surface);
      if (!row) {
        await addMetadataRow(surface);
        row = await findEmptyMetadataRow(surface);
      }
      if (!row) throw new Error(`${key} 메타데이터 입력 행을 만들지 못했습니다.`);
      await row.locator('input').nth(0).fill(key);
      changed = true;
    }

    const valueInput = row.locator('input').nth(1);
    if (await valueInput.inputValue() !== value) {
      await valueInput.fill(value);
      changed = true;
    }
  }
  return changed;
}

async function duplicateMetadataKeys(surface: Locator): Promise<string[]> {
  const rows = surface.locator('tbody tr').filter({ hasText: '이미 존재하는 Key값 입니다.' });
  const keys: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const key = (await rows.nth(index).locator('input').first().inputValue().catch(() => '')).trim();
    if (key && !keys.includes(key)) keys.push(key);
  }
  return keys;
}

async function assertMetadataKeysAreUnique(surface: Locator): Promise<void> {
  const keys = await duplicateMetadataKeys(surface);
  if (keys.length === 0) return;
  throw new Error(
    `이미지 메타데이터 저장 요청이 나가지 않았습니다. 화면에 "이미 존재하는 Key값 입니다."가 있습니다 (${keys.join(', ')})`,
  );
}

async function expectRequiredMetadata(surface: Locator): Promise<void> {
  for (const [key, value] of REQUIRED_METADATA) {
    const row = await findMetadataRow(surface, key);
    expect(row, `${key} 이미지 메타데이터 행`).toBeDefined();
    await expect(row!.locator('input').nth(1)).toHaveValue(value);
  }
}

async function openMetadataManagement(
  page: Page,
  imageName: string,
): Promise<Locator> {
  await openContrabassMenuList(
    page,
    CONTRABASS_MENU.image,
    TEST_ENV.projectName,
  );
  const row = await findTableRow(page, imageName);
  await openRowAction(page, row, /메타데이터 관리|Manage Metadata/i);
  return metadataSurface(page);
}

export async function addImageQemuMetadata(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const imageName = selectedImageName();
  let surface = page.locator('body');
  let changed = false;
  await step(1, 3, '이미지 메타데이터 화면 진입', async () => {
    surface = await openMetadataManagement(page, imageName);
    detail({ image: imageName });
  });
  await step(2, 3, '필수 메타데이터 입력', async () => {
    changed = await setRequiredMetadata(surface);
    detail({
      hw_qemu_guest_agent: 'yes',
      hw_require_fsfreeze: 'yes',
      changed: changed ? 'yes' : 'no',
    });
  });

  await step(3, 3, '메타데이터 저장 확인', async () => {
  if (changed) {
    // 저장 버튼은 메인 콘텐츠 바깥의 고정 하단 영역에 렌더링된다.
    const save = page.getByRole('button', { name: /저장|Save/i }).last();
    await expect(save).toBeVisible({ timeout: 10_000 });
    await expect(save).toBeEnabled();
    await assertMetadataKeysAreUnique(surface);
    const responsePromise = page.waitForResponse(response => {
      const pathname = new URL(response.url()).pathname;
      return ['POST', 'PUT'].includes(response.request().method())
        && /\/compute\/images\/[^/]+\/metadata$/.test(pathname);
    }, { timeout: 30_000 });
    void responsePromise.catch(() => undefined);
    await save.click();
    await assertMetadataKeysAreUnique(surface);
    await assertContrabassResponse(await responsePromise, '이미지 메타데이터 저장');
    surface = await openMetadataManagement(page, imageName);
  }

  await expectRequiredMetadata(surface);
  await captureStep(page, testInfo, 'INT-CON-016-success');
  });
}
