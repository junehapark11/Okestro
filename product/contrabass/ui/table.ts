import { expect, type Locator, type Page } from '@playwright/test';
import { waitForContrabassListReady } from './screen';
import {
  isContrabassDetailPath,
  contrabassMenuForPath,
  openContrabassMenuList,
  refreshContrabassMenuList,
} from './menu';

export async function findTableRow(page: Page, name: string): Promise<Locator> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    try {
      await applySearch(page, name);
      const row = page.locator('tbody tr').filter({ hasText: name }).first();
      await expect(row).toBeVisible({
        timeout: attempt === 1 ? 25_000 : 35_000,
      });
      return row;
    } catch (error) {
      lastError = error;
      if (attempt >= 2) break;
      await refreshContrabassMenuList(page).catch(() => undefined);
      await page.waitForTimeout(2_000);
    }
  }
  throw lastError;
}

export async function waitForTableStatus(
  page: Page,
  path: string,
  name: string,
  expected: RegExp,
  timeout = 10 * 60_000,
  intervals = [2_000, 5_000, 10_000, 15_000],
): Promise<string> {
  const menu = contrabassMenuForPath(path);
  await openContrabassMenuList(page, menu);
  return waitForListRowStatus(page, name, expected, timeout, intervals);
}

/** 테이블 행의 radio를 우선 선택하고, 없는 화면에서는 행 자체를 선택한다. */
export async function selectTableRow(
  row: Locator,
): Promise<void> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    try {
      await expect(row).toBeVisible({
        timeout: attempt === 1 ? 25_000 : 35_000,
      });
      const radio = row.getByRole('radio').first();
      if (await radio.count() > 0) {
        await radio.check({ force: true });
        await expect(radio).toBeChecked();
        return;
      }
      await row.click();
      return;
    } catch (error) {
      lastError = error;
      if (attempt >= 2) break;
      await row.page().waitForTimeout(2_000);
    }
  }
  throw lastError;
}

/** 체크박스 행을 요청한 상태로 맞춘다. */
export async function setTableRowChecked(
  row: Locator,
  checked: boolean,
): Promise<void> {
  const roleCheckbox = row.getByRole('checkbox').first();
  const checkbox = await roleCheckbox.count() > 0
    ? roleCheckbox
    : row.locator('input[type="checkbox"]').first();
  await expect(checkbox).toBeVisible({ timeout: 15_000 });
  if (checked) {
    await checkbox.check({ force: true });
    await expect(checkbox).toBeChecked();
  } else {
    await checkbox.uncheck({ force: true });
    await expect(checkbox).not.toBeChecked();
  }
}

export type OpenRowActionOptions = {
  actionLabel?: string;
  maxAttempts?: number;
  /** 재시도 전 목록 새로고침 (전원·리부트 등 행 상태가 바뀐 뒤 메뉴가 안 열릴 때) */
  refreshListOnRetry?: boolean;
};

export async function openRowAction(
  page: Page,
  row: Locator,
  actionName: string | RegExp,
  options: OpenRowActionOptions = {},
): Promise<void> {
  // 이름 칸 등 링크형 버튼(ant-btn link between-cell-value)은 누르면 상세 화면으로 넘어가므로 후보에서 뺀다.
  const actionButton = 'button:not(.between-cell-value):not(.ant-btn-link):not(.link)';
  const actionCandidates = [
    row.getByRole('button', { name: 'more_horiz', exact: true }).last(),
    row.getByRole('button', { name: /more_horiz|작업|…|\.\.\./ }).last(),
    row.locator('td').last().locator(actionButton).last(),
    row.locator(actionButton).last(),
  ];
  const listUrl = page.url();
  const maxAttempts = options.maxAttempts ?? 2;
  const actionLabel = options.actionLabel ?? String(actionName);
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    // 앞 시도에서 다른 화면(상세 등)으로 넘어갔으면 목록으로 되돌아온 뒤 다시 시도한다.
    if (attempt > 1 && page.url() !== listUrl) {
      console.warn(`[행 작업] 목록 화면을 벗어나 되돌아갑니다: ${new URL(page.url()).pathname}`);
      await page.goBack({ waitUntil: 'domcontentloaded' }).catch(() => undefined);
      if (page.url() !== listUrl) {
        await page.goto(listUrl, { waitUntil: 'domcontentloaded' }).catch(() => undefined);
      }
      await waitForContrabassListReady(page).catch(() => undefined);
    }
    if (attempt > 1 && options.refreshListOnRetry) {
      await refreshContrabassMenuList(page).catch(() => undefined);
      await page.waitForTimeout(2_000);
    }
    await page.keyboard.press('Escape').catch(() => undefined);
    await expect(row, '작업을 수행할 행이 화면에 표시되어야 합니다.').toBeVisible();
    await row.scrollIntoViewIfNeeded();
    await row.hover().catch(() => undefined);

    for (const action of actionCandidates) {
      if (!await action.isVisible().catch(() => false)) continue;
      await expect(action).toBeEnabled();
      await action.hover();

      let menu = await visibleRowActionMenu(page, actionName);
      if (!menu) {
        await action.click({ timeout: 5_000 }).catch(() => undefined);
        menu = await visibleRowActionMenu(page, actionName);
      }
      if (!menu) continue;

      try {
        await expect(menu).not.toHaveClass(/ant-slide-.*-(enter|leave)/);
        const item = menu.getByRole('menuitem', { name: actionName })
          .or(menu.locator('.ant-dropdown-menu-item').filter({ hasText: actionName }))
          .last();
        await expect(item).toBeVisible();
        await expect(item).not.toHaveAttribute('aria-disabled', 'true');
        await expect(item).not.toHaveClass(/ant-dropdown-menu-item-disabled/);
        await item.hover({ force: true });
        await item.click({ timeout: 5_000 })
          .catch(() => item.click({ force: true, timeout: 5_000 }));
        return;
      } catch (error) {
        if (page.isClosed()) throw error;
        await page.keyboard.press('Escape').catch(() => undefined);
      }
    }
    if (attempt < maxAttempts) {
      console.warn(`[행 작업] 행 작업 메뉴에서 "${actionLabel}"을 실행하지 못해 다시 시도합니다 (${attempt + 1}/${maxAttempts}).`);
    }
  }
  throw new Error(`행 작업 메뉴에서 "${actionLabel}"을 실행하지 못했습니다 (${maxAttempts}회 시도).`);
}

async function visibleRowActionMenu(page: Page, actionName: string | RegExp): Promise<Locator | undefined> {
  const item = page.getByRole('menuitem', { name: actionName })
    .or(page.locator('.ant-dropdown-menu-item').filter({ hasText: actionName }));
  const candidates = [
    page.locator('.ant-dropdown').filter({ visible: true }).filter({ has: item }).last(),
    page.locator('.ant-dropdown-menu').filter({ visible: true }).filter({ has: item }).last(),
  ];
  for (const candidate of candidates) {
    if (await candidate.waitFor({ state: 'visible', timeout: 2_000 })
      .then(() => true).catch(() => false)) return candidate;
  }
  return undefined;
}

const SEARCH_INPUT = [
  '.ant-input-search input',
  '.table-search input',
  'input[placeholder*="항목 이름 또는 값을 입력해 주세요"]',
  'input[placeholder*="Please enter"]',
].join(', ');

export async function applySearch(page: Page, name: string): Promise<void> {
  const appliedTerms = await page
    .locator('.ant-tag:visible:has(.ant-tag-close-icon) .tag-wrap-text')
    .allInnerTexts();
  if (
    appliedTerms.length > 0
    && appliedTerms.every(term => term.trim() === name)
  ) {
    await waitForContrabassListReady(page);
    return;
  }

  await clearSearch(page);
  const search = page.locator(SEARCH_INPUT).first();
  if (!await search.isVisible().catch(() => false)) return;
  await search.fill(name);
  const searchButton = page.locator('.ant-input-search-button').first()
    .or(page.getByRole('button', { name: '조회', exact: true }).first());
  if (await searchButton.isVisible().catch(() => false)) {
    await searchButton.click();
  } else {
    await search.press('Enter');
  }
  await waitForContrabassListReady(page);
}

/** 목록을 이름으로 검색하고 로딩이 끝난 뒤 행을 찾는다. 없으면 undefined. */
export async function optionalRow(page: Page, name: string): Promise<Locator | undefined> {
  await applySearch(page, name);
  const row = page.locator('tbody tr').filter({ hasText: name }).first();
  return await row.isVisible().catch(() => false) ? row : undefined;
}

/**
 * 현재 목록에 남은 채 행 상태를 기다린다.
 * 새로고침 버튼 또는 현재 왼쪽 메뉴를 사용하고 page.goto는 쓰지 않는다.
 */
export async function waitForListRowStatus(
  page: Page,
  name: string,
  expected: RegExp,
  timeout = 10 * 60_000,
  intervals = [2_000, 5_000, 10_000, 15_000],
): Promise<string> {
  let rowText = '';
  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, name);
    if (!row) return '';
    rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${name} entered an error state: ${rowText}`);
    }
    return rowText;
  }, { timeout, intervals }).toMatch(expected);
  return rowText;
}

export async function openParentDetailTab(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
  forceReopen = false,
): Promise<Locator | undefined> {
  const menu = contrabassMenuForPath(listPath);
  const pathname = new URL(page.url()).pathname;
  const tab = page.getByRole('tab', { name: tabName }).first();
  const parentVisible = await page.getByText(parentName, { exact: true }).first()
    .isVisible()
    .catch(() => false);
  const openTab = async () => {
    const panel = await selectDetailTab(page, tab, tabName);
    await waitForContrabassListReady(page);
    return panel;
  };

  if (
    !forceReopen
    && isContrabassDetailPath(pathname, menu.pathPrefix)
    && parentVisible
    && await tab.isVisible().catch(() => false)
  ) {
    return openTab();
  }

  await openContrabassMenuList(page, menu);
  const parentRow = await optionalRow(page, parentName);
  if (!parentRow) return undefined;
  const detailLink = parentRow.getByRole('link', { name: parentName, exact: true }).first();
  if (await detailLink.isVisible().catch(() => false)) await detailLink.click();
  else await parentRow.getByText(parentName, { exact: true }).first().click();
  await expect(tab).toBeVisible({ timeout: 15_000 });
  return openTab();
}

export async function clearSearch(page: Page): Promise<void> {
  const chipClose = page.locator(
    '.ant-tag .anticon-close, .ant-tag-close-icon, .ant-select-selection-item-remove, [class*="search-tag"] button',
  );
  for (let index = 0; index < 10 && await chipClose.count(); index += 1) {
    const close = chipClose.first();
    if (!await close.isVisible().catch(() => false)) break;
    await close.click();
  }
  const search = page.locator(SEARCH_INPUT).first();
  if (await search.isVisible().catch(() => false) && (await search.inputValue().catch(() => ''))) {
    await search.fill('');
    const searchButton = page.locator('.ant-input-search-button').first()
      .or(page.getByRole('button', { name: '조회', exact: true }).first());
    if (await searchButton.isVisible().catch(() => false)) await searchButton.click();
    else await search.press('Enter');
  }
  await waitForContrabassListReady(page);
}

export async function selectDetailTab(
  page: Page,
  tab: Locator,
  panelName: RegExp,
): Promise<Locator> {
  await expect(tab).toBeVisible({ timeout: 10_000 });

  const panel = page.getByRole('tabpanel', { name: panelName }).first();
  const label = panelName.source.split('|')[0];
  await expect.poll(async () => {
    const selected = await tab.getAttribute('aria-selected') === 'true';
    const open = await panel.isVisible().catch(() => false);
    if (selected && open) return true;
    await tab.click();
    return false;
  }, {
    timeout: 15_000,
    intervals: [200, 500, 1_000],
    message: `${label} 탭이 선택되지 않았습니다`,
  }).toBe(true);
  return panel;
}
