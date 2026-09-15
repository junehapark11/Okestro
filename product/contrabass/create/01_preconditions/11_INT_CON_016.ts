import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { selectedImageName, TEST_ENV } from '../../support/env';
import {
  assertContrabassResponse,
  CONTRABASS_MENU,
  findTableRow,
  openContrabassMenuList,
  openRowAction,
  switchProject,
} from '../../utils';

const REQUIRED_METADATA = [
  ['hw_qemu_guest_agent', 'yes'],
  ['hw_require_fsfreeze', 'yes'],
] as const;

async function metadataSurface(page: Page): Promise<Locator> {
  await expect(
    page.getByText(/메타데이터 관리|Metadata Management/i).first(),
  ).toBeVisible({ timeout: 15_000 });
  return page.locator('main, .content, #okestro-contrabass').last();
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
    let row = await findMetadataRow(surface, key);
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
  await switchProject(page, TEST_ENV.projectName);
  let surface = await openMetadataManagement(page, imageName);
  const changed = await setRequiredMetadata(surface);

  if (changed) {
    // 저장 버튼은 메인 콘텐츠 바깥의 고정 하단 영역에 렌더링된다.
    const save = page.getByRole('button', { name: /저장|Save/i }).last();
    await expect(save).toBeVisible({ timeout: 10_000 });
    await expect(save).toBeEnabled();
    const responsePromise = page.waitForResponse(response => {
      const pathname = new URL(response.url()).pathname;
      return ['POST', 'PUT'].includes(response.request().method())
        && /\/compute\/images\/[^/]+\/metadata$/.test(pathname);
    }, { timeout: 30_000 });
    await save.click();
    await assertContrabassResponse(await responsePromise, '이미지 메타데이터 저장');
    surface = await openMetadataManagement(page, imageName);
  }

  await expectRequiredMetadata(surface);
  await captureStep(page, testInfo, 'INT_CON_016-success');
}
