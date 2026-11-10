import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { selectedImageName, TEST_ENV } from '../../support/env';
import {
  assertContrabassResponse,
  dismissVisibleCloudViewPanel,
} from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';

const REQUIRED_METADATA = [
  ['hw_qemu_guest_agent', 'yes'],
  ['hw_require_fsfreeze', 'yes'],
] as const;

function metadataManagementHeading(page: Page): Locator {
  return page.getByRole('heading', { name: /^메타데이터 관리$|^Metadata Management$/i }).first();
}

function imageMetadataTab(page: Page): Locator {
  return page.getByRole('tab', { name: /^메타데이터$|^Metadata$/i }).first();
}

function metadataKeyValueTable(root: Page | Locator): Locator {
  return root.locator('table').filter({ hasText: /Key/i }).filter({ hasText: /Value/i }).first();
}

/** 305tst: 메타데이터 관리 제목 dialog 또는 Key/Value 편집 dialog */
async function metadataDialog(page: Page): Promise<Locator> {
  const heading = metadataManagementHeading(page);
  const titled = page
    .locator('.ant-modal:visible, [role="dialog"]:visible')
    .filter({ has: heading })
    .last();
  if (await titled.isVisible().catch(() => false)) return titled;

  return page
    .locator('.ant-modal:visible, [role="dialog"]:visible')
    .filter({ has: metadataKeyValueTable(page) })
    .last();
}

async function metadataTabPanel(page: Page): Promise<Locator | undefined> {
  const tab = imageMetadataTab(page);
  if (!await tab.isVisible().catch(() => false)) return undefined;
  const panel = page.getByRole('tabpanel', { name: /^메타데이터$|^Metadata$/i }).first();
  if (!await panel.isVisible().catch(() => false)) return undefined;
  return panel;
}

async function activateImageMetadataTab(page: Page): Promise<void> {
  const tab = imageMetadataTab(page);
  if (!await tab.isVisible().catch(() => false)) return;
  if ((await tab.getAttribute('aria-selected')) !== 'true') {
    await tab.click();
  }
  await expect(tab).toHaveAttribute('aria-selected', 'true', { timeout: 10_000 });
}

/** 이미지 상세·dialog·전용 화면 등 환경별 진입 후 편집 surface를 연다. */
async function openImageMetadataEditor(page: Page): Promise<void> {
  const manage = page.getByRole('button', { name: /메타데이터 관리|Manage Metadata/i }).first();
  if (await manage.isVisible().catch(() => false)) {
    await manage.click();
    return;
  }
  await activateImageMetadataTab(page);
}

async function metadataSurface(page: Page): Promise<Locator> {
  const heading = metadataManagementHeading(page);

  await expect.poll(async () => {
    if (await (await metadataDialog(page)).isVisible().catch(() => false)) return 'dialog';
    if (await heading.isVisible().catch(() => false)) return 'page';
    const panel = await metadataTabPanel(page);
    if (panel && await metadataKeyValueTable(panel).isVisible().catch(() => false)) return 'tab';
    return '';
  }, {
    timeout: 20_000,
    message: '메타데이터 관리 화면이 열리지 않았습니다.',
  }).not.toBe('');

  const dialog = await metadataDialog(page);
  if (await dialog.isVisible().catch(() => false)) {
    return dialog;
  }

  const tabPanel = await metadataTabPanel(page);
  if (tabPanel && await metadataKeyValueTable(tabPanel).isVisible().catch(() => false)) {
    return tabPanel;
  }

  const section = page.locator('section, div').filter({
    has: heading,
  }).filter({
    has: metadataKeyValueTable(page),
  }).first();
  if (await section.isVisible().catch(() => false)) {
    return section;
  }

  const main = page.getByRole('main').filter({ has: heading }).first();
  await expect(main).toBeVisible({ timeout: 10_000 });
  return main;
}

async function metadataTable(surface: Locator): Promise<Locator> {
  const antTable = surface
    .locator('.ant-table')
    .filter({ hasText: /Key[\s\S]*Value/i })
    .first();
  if (await antTable.isVisible().catch(() => false)) {
    return antTable;
  }
  const table = surface
    .locator('table')
    .filter({ hasText: /Key/i })
    .filter({ hasText: /Value/i })
    .first();
  await expect(table).toBeVisible({ timeout: 15_000 });
  return table;
}

async function metadataRows(surface: Locator): Promise<Locator> {
  const table = await metadataTable(surface);
  return table.locator('tbody tr:has(input)');
}

const METADATA_SUBMIT_BUTTON = /^(저장|Save|확인|Confirm)$/i;

async function metadataSaveButton(page: Page, surface: Locator): Promise<Locator> {
  const dialog = await metadataDialog(page);
  if (await dialog.isVisible().catch(() => false)) {
    const dialogSubmit = dialog.getByRole('button', { name: METADATA_SUBMIT_BUTTON }).last();
    if (await dialogSubmit.isVisible().catch(() => false)) {
      return dialogSubmit;
    }
  }
  const scoped = surface.getByRole('button', { name: METADATA_SUBMIT_BUTTON }).last();
  if (await scoped.isVisible().catch(() => false)) {
    return scoped;
  }
  const mainFooter = page.getByRole('main').getByRole('button', { name: METADATA_SUBMIT_BUTTON }).last();
  if (await mainFooter.isVisible().catch(() => false)) {
    return mainFooter;
  }
  const save = page.getByRole('button', { name: METADATA_SUBMIT_BUTTON }).last();
  await expect(save).toBeVisible({ timeout: 10_000 });
  return save;
}

async function dismissMetadataDialogIfOpen(page: Page): Promise<void> {
  const dialog = await metadataDialog(page);
  if (!await dialog.isVisible().catch(() => false)) return;
  const cancel = dialog.getByRole('button', { name: /취소|Cancel/i }).first();
  if (await cancel.isVisible().catch(() => false)) {
    await cancel.click();
  } else {
    await page.keyboard.press('Escape').catch(() => undefined);
  }
  await expect(dialog).toBeHidden({ timeout: 15_000 }).catch(() => undefined);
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
  await dismissVisibleCloudViewPanel(page);
  const row = await findTableRow(page, imageName);
  await dismissVisibleCloudViewPanel(page);
  await openRowAction(page, row, /메타데이터 관리|Manage Metadata/i);
  await openImageMetadataEditor(page);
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
    const save = await metadataSaveButton(page, surface);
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
    await dismissMetadataDialogIfOpen(page);
    surface = await openMetadataManagement(page, imageName);
  }

  await expectRequiredMetadata(surface);
  await captureStep(page, testInfo, 'INT-CON-016-success');
  });
}
