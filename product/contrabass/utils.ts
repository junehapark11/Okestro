import {
  expect,
  type Locator,
  type Page,
  type Response,
} from '@playwright/test';

import { searchByKeyword } from '../../common/utils/actions';
import { isSuccessfulReturnCode } from './support/api-response.mjs';

export async function assertContrabassResponse(
  response: Response,
  label: string,
): Promise<Record<string, unknown>> {
  if (!response.ok()) {
    throw new Error(
      `${label} 요청이 실패했습니다. HTTP ${response.status()}: ${(await response.text()).slice(0, 500)}`,
    );
  }
  const contentType = response.headers()['content-type'] || '';
  if (!contentType.includes('application/json')) return {};
  let payload: Record<string, unknown>;
  try {
    payload = await response.json() as Record<string, unknown>;
  } catch (error) {
    // 화면 전환과 동시에 Chromium이 응답 본문을 폐기하는 경우가 있다. 이 경우에는
    // 이미 확인한 HTTP 2xx와 뒤이은 화면 반영 검증으로 성공 여부를 확정한다.
    if (error instanceof Error && error.message.includes('Network.getResponseBody')) return {};
    throw error;
  }
  const returnCode = payload.returnCode;
  if (!isSuccessfulReturnCode(returnCode)) {
    throw new Error(`${label} returnCode가 실패입니다: ${JSON.stringify(payload)}`);
  }
  return payload;
}

/** CONTRABASS 연결 확인 오버레이가 끝나고 현재 프로젝트 헤더가 안정화될 때까지 기다린다. */
export async function waitForContrabassReady(
  page: Page,
  expectedProject?: string,
): Promise<void> {
  const current = page.locator('.btn-navigator .name-sub').first();
  const connectionCheck = page.getByText(/접속 정보를 확인하고 있습니다\.\s*잠시만 기다려 주세요/).first();

  await expect.poll(async () => {
    const [headerVisible, overlayVisible] = await Promise.all([
      current.isVisible().catch(() => false),
      connectionCheck.isVisible().catch(() => false),
    ]);
    if (!headerVisible || overlayVisible) return false;
    if (!expectedProject) return true;
    return (await current.innerText()).trim() === expectedProject;
  }, {
    timeout: 120_000,
    intervals: [250, 500, 1_000, 2_000],
  }).toBe(true);
}

/** 목록 데이터 로딩 오버레이가 사라질 때까지 기다린다. */
export async function waitForContrabassListReady(page: Page): Promise<void> {
  await expect.poll(async () => page.locator('.ant-spin-blur').count(), {
    timeout: 30_000,
    intervals: [250, 500, 1_000],
  }).toBe(0);
}

/** 배포 버전별 placeholder 차이를 피하기 위해 라벨 다음 숫자 입력을 우선 찾는다. */
export async function numberInputByLabel(
  page: Page,
  label: string | RegExp,
  legacyPlaceholder: string,
): Promise<Locator> {
  const labeledInput = page
    .getByRole('heading', { name: label })
    .first()
    .locator('xpath=following::input[1]');
  if (await labeledInput.isVisible().catch(() => false)) return labeledInput;

  const legacyInput = page.getByPlaceholder(legacyPlaceholder, { exact: true });
  await expect(legacyInput).toBeVisible({ timeout: 10_000 });
  return legacyInput;
}

/** 라벨로 숫자 입력을 찾아 값을 설정하고 실제 반영까지 확인한다. */
export async function fillNumberByLabel(
  page: Page,
  label: string | RegExp,
  legacyPlaceholder: string,
  value: string,
): Promise<void> {
  const input = await numberInputByLabel(page, label, legacyPlaceholder);
  await input.fill(value);
  await input.press('Tab');
  await expect(input).toHaveValue(value);
}

/** CONTRABASS 목록 경로로 이동해 제품·목록 로딩이 끝날 때까지 기다린다. */
export async function openContrabassList(
  page: Page,
  path: string,
  expectedProject?: string,
): Promise<void> {
  await page.goto(path, { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page, expectedProject);
  await waitForContrabassListReady(page).catch(() => undefined);
}

export async function switchProject(page: Page, projectName: string): Promise<void> {
  const current = page.locator('.btn-navigator .name-sub').first();
  if (
    !new URL(page.url()).pathname.startsWith('/contrabass/')
    || !await current.isVisible().catch(() => false)
  ) {
    await page.goto('/contrabass/dashboard', { waitUntil: 'domcontentloaded' });
  }
  await waitForContrabassReady(page);
  if ((await current.innerText()).trim() === projectName) {
    return;
  }

  await page.locator('.btn-navigator').first().click();
  const popover = page.locator('.ant-popover.navigator-wrap').first();
  await expect(popover).toBeVisible();
  const search = popover.locator('input').first();
  await search.fill(projectName);
  const projectButton = popover.getByRole('button', { name: projectName, exact: true });
  await expect(projectButton).toBeVisible({ timeout: 20_000 });
  await projectButton.click();
  await popover.locator('button').filter({ hasText: /확인|Confirm/ }).first().click();
  await expect(popover).toBeHidden({ timeout: 20_000 });
  await waitForContrabassReady(page, projectName);
}

export async function findTableRow(page: Page, name: string): Promise<Locator> {
  try {
    await searchByKeyword(page, name);
  } catch {
    const search = page.locator(
      '.ant-input-search input, .table-search input, input[placeholder*="항목 이름"], input[placeholder*="Please enter"]',
    ).first();
    await expect(search).toBeVisible({ timeout: 20_000 });
    await search.fill(name);
    await search.press('Enter');
  }
  const row = page.locator('tbody tr').filter({ hasText: name }).first();
  await expect(row).toBeVisible({ timeout: 20_000 });
  return row;
}

export async function waitForTableStatus(
  page: Page,
  path: string,
  name: string,
  expected: RegExp,
  timeout = 10 * 60_000,
): Promise<string> {
  let rowText = '';
  await expect.poll(async () => {
    await page.goto(path, { waitUntil: 'domcontentloaded' });
    const row = await findTableRow(page, name);
    rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${name} entered an error state: ${rowText}`);
    }
    return rowText;
  }, { timeout, intervals: [2_000, 5_000, 10_000, 15_000] }).toMatch(expected);
  return rowText;
}

export async function selectByLabel(
  root: Page | Locator,
  label: RegExp,
  option: string | RegExp,
): Promise<void> {
  const namedSelector = root.getByRole('combobox', { name: label }).first();
  const item = root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
  const fallbackSelector = item
    .getByRole('combobox')
    .or(item.locator('.ant-select-selector'))
    .first();
  const selector = await namedSelector.isVisible().catch(() => false)
    ? namedSelector
    : fallbackSelector;
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = 'goto' in root ? root : root.page();
  const roleOption = page.getByRole('option', { name: option }).first();
  if (await roleOption.isVisible().catch(() => false)) {
    await roleOption.click();
    return;
  }
  const optionItem = page.locator('.ant-select-dropdown:visible .ant-select-item-option')
    .filter({ hasText: option })
    .first();
  if (await optionItem.isVisible().catch(() => false)) {
    await optionItem.click();
    return;
  }
  const textTarget = typeof option === 'string'
    ? page.locator('.ant-select-dropdown:visible').getByText(option, { exact: true }).first()
    : page.locator('.ant-select-dropdown:visible').getByText(option).first();
  await expect(textTarget).toBeVisible({ timeout: 10_000 });
  await textTarget.click();
}

export async function fillPlaceholder(
  root: Page | Locator,
  placeholder: string | RegExp,
  value: string,
): Promise<void> {
  const input = root.getByPlaceholder(placeholder).first();
  await expect(input).toBeVisible({ timeout: 20_000 });
  await expect(input).toBeEnabled();
  await input.click();
  await input.fill(value);
}

/** 목록 화면의 `+ 생성` / `생성`만 누른다. 모달 제출 버튼과 섞지 않는다. */
export async function clickListCreate(page: Page): Promise<void> {
  const create = page.getByRole('button', { name: /^\+\s*생성$/ }).first()
    .or(page.getByRole('button', { name: /생성|Create/ }).first());
  await expect(create).toBeVisible({ timeout: 15_000 });
  await expect(create).toBeEnabled();
  await create.click();
}

/**
 * 생성 화면은 모달·드로어·본문 페이지일 수 있다.
 * Ant Design 제목은 heading이 아니라 `.ant-modal-title` / `.ant-drawer-title`인 경우가 많다.
 */
export async function waitForCreateSurface(
  page: Page,
  heading: string | RegExp,
): Promise<Locator> {
  const modalTitle = page.locator('.ant-modal:visible .ant-modal-title').filter({ hasText: heading }).first();
  const drawerTitle = page.locator('.ant-drawer:visible .ant-drawer-title').filter({ hasText: heading }).first();
  const headingEl = page.getByRole('heading', { name: heading }).first();
  await expect.poll(async () => (
    await modalTitle.isVisible().catch(() => false)
    || await drawerTitle.isVisible().catch(() => false)
    || await headingEl.isVisible().catch(() => false)
  ), { timeout: 20_000 }).toBe(true);

  const antModalWithTitle = page.locator('.ant-modal:visible').filter({
    has: page.locator('.ant-modal-title').filter({ hasText: heading }),
  }).first();
  if (await antModalWithTitle.isVisible().catch(() => false)) {
    return antModalWithTitle;
  }

  const antDrawerWithTitle = page.locator('.ant-drawer:visible').filter({
    has: page.locator('.ant-drawer-title').filter({ hasText: heading }),
  }).first();
  if (await antDrawerWithTitle.isVisible().catch(() => false)) {
    return antDrawerWithTitle;
  }

  const dialogWithTitle = page.getByRole('dialog').filter({
    has: page.getByRole('heading', { name: heading }),
  }).first();
  if (await dialogWithTitle.isVisible().catch(() => false)) {
    return dialogWithTitle;
  }

  return page.locator('main, .content, #okestro-contrabass').last();
}

async function isAntModalSurface(surface: Locator): Promise<boolean> {
  return surface.evaluate((element) => {
    if (!(element instanceof Element)) return false;
    return Boolean(
      element.closest('.ant-modal')
      || element.classList.contains('ant-modal')
      || element.classList.contains('ant-modal-content')
      || element.classList.contains('ant-modal-body'),
    );
  }).catch(() => false);
}

/** surface 안의 제출 `생성`/`Create`/`확인`만 클릭한다. 목록 `+ 생성`은 제외. */
async function clickCreateSubmitInSurface(surface: Locator): Promise<void> {
  const exactCreate = surface.getByRole('button', { name: '생성', exact: true });
  const exactCreateEn = surface.getByRole('button', { name: 'Create', exact: true });
  const confirm = surface.getByRole('button', { name: '확인', exact: true });

  let button = exactCreate.last();
  if (!(await exactCreate.count()) || !(await exactCreate.last().isVisible().catch(() => false))) {
    if (await exactCreateEn.count() && await exactCreateEn.last().isVisible().catch(() => false)) {
      button = exactCreateEn.last();
    } else {
      button = confirm.last();
    }
  }

  await expect(button).toBeVisible({ timeout: 15_000 });
  await expect(button).toBeEnabled();
  await button.scrollIntoViewIfNeeded().catch(() => undefined);
  const force = await isAntModalSurface(surface);
  await button.click(force ? { force: true } : undefined);
}

/**
 * surface 안에서만 생성 제출을 누르고 API 응답을 검증한다.
 * 페이지 전역 `.first()` / `.last()`로 `생성`을 고르지 않는다.
 */
export async function submitCreateForm(
  page: Page,
  surface: Locator,
  matcher: (url: string, method: string) => boolean,
  label: string,
): Promise<Response> {
  const responsePromise = page.waitForResponse(
    response => matcher(response.url(), response.request().method()),
    { timeout: 30_000 },
  );
  await clickCreateSubmitInSurface(surface);
  const response = await responsePromise;
  await assertContrabassResponse(response, label);
  return response;
}

export function pageCreateSurface(page: Page): Locator {
  // 전체 페이지형 생성 화면의 제출 버튼은 본문 밖의 고정 footer에 렌더링될 수 있다.
  // 정확한 `생성`/`Create` 버튼만 고르는 submit helper에 body 전체를 전달한다.
  return page.locator('body');
}

export async function openRowAction(
  page: Page,
  row: Locator,
  actionName: string | RegExp,
): Promise<void> {
  const action = row.getByRole('button', { name: /more_horiz|작업/ }).first()
    .or(row.locator('button').filter({ hasText: /more_horiz|작업/ }).first());
  await action.scrollIntoViewIfNeeded();
  await action.click();
  const item = page.getByRole('menuitem', { name: actionName }).first()
    .or(page.locator('.ant-dropdown-menu-item, .ant-dropdown-menu-title-content')
      .filter({ hasText: actionName })
      .first());
  await expect(item).toBeVisible({ timeout: 10_000 });
  await item.click();
}

const SEARCH_INPUT = [
  '.ant-input-search input',
  '.table-search input',
  'input[placeholder*="항목 이름 또는 값을 입력해 주세요"]',
  'input[placeholder*="Please enter"]',
].join(', ');

export type DeleteResourceOptions = {
  confirmationCheckbox?: RegExp;
};

async function applySearch(page: Page, name: string): Promise<void> {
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

async function optionalRow(page: Page, name: string): Promise<Locator | undefined> {
  await applySearch(page, name);
  const row = page.locator('tbody tr').filter({ hasText: name }).first();
  return await row.isVisible().catch(() => false) ? row : undefined;
}

async function visibleDeleteModal(page: Page): Promise<Locator | undefined> {
  const modal = page.locator('.ant-modal:visible').last();
  return await modal.isVisible().catch(() => false) ? modal : undefined;
}

async function clickFirstEnabled(buttons: Locator): Promise<boolean> {
  for (let index = 0; index < await buttons.count(); index += 1) {
    const button = buttons.nth(index);
    if (await button.isVisible().catch(() => false) && await button.isEnabled().catch(() => false)) {
      await button.click();
      return true;
    }
  }
  return false;
}

async function openDeleteModal(
  page: Page,
  row: Locator,
  resourceName: string,
): Promise<void> {
  // 키페어 등: 행의 '삭제' 열에 trash 아이콘만 있는 경우 (accessible name이 delete 리거처일 수 있음)
  const rowIconDelete = row.getByRole('button', { name: /삭제|해지|해제|delete|Delete|Release/i }).first()
    .or(row.getByText(/^(해지|해제|삭제)$/))
    .or(row.locator('button:has(.anticon-delete), button:has(.anticon-delete-outlined)').first())
    .or(row.locator('td').last().getByRole('button').last());
  if (await clickFirstEnabled(rowIconDelete)) {
    if (await visibleDeleteModal(page)) return;
  }

  const checkbox = row.locator('input[type="checkbox"]').first();
  const checkboxWrapper = row.locator('.ant-checkbox-wrapper, .ant-checkbox').first();
  if (await checkbox.isVisible().catch(() => false)) {
    if (!await checkbox.isChecked()) await checkbox.check({ force: true });
  } else if (await checkboxWrapper.isVisible().catch(() => false)) {
    if (!await checkboxWrapper.locator('.ant-checkbox-checked, input:checked').count()) {
      await checkboxWrapper.click({ force: true });
    }
  }

  const topDelete = page.getByRole('button', { name: /^(삭제|해지|Delete|Release)$/i });
  if (await clickFirstEnabled(topDelete)) {
    if (await visibleDeleteModal(page)) return;
  }

  const action = row.getByRole('button', { name: /more_horiz|작업/ }).first()
    .or(row.locator('button').filter({ hasText: /more_horiz|작업/ }).first())
    .or(row.locator('.ant-dropdown-trigger').first())
    .or(row.locator('td').last().locator('button').last());
  if (await clickFirstEnabled(action)) {
    if (await visibleDeleteModal(page)) return;

    const deleteItem = page
      .locator('.ant-dropdown:visible, .ant-popover:visible')
      .getByText(/^(삭제|해지|Delete|Release)$/i)
      .first();
    if (await deleteItem.isVisible().catch(() => false)) {
      await deleteItem.click();
      if (await visibleDeleteModal(page)) return;
    }
  }

  throw new Error(`[삭제] "${resourceName}" 행에서 삭제 동작 또는 확인 팝업을 찾지 못했습니다.`);
}

async function confirmDelete(
  page: Page,
  resourceName: string,
  options: DeleteResourceOptions,
): Promise<Locator> {
  const modal = page.locator('.ant-modal:visible').last();
  await expect(modal, `[삭제] "${resourceName}" 삭제 확인 팝업`).toBeVisible({ timeout: 10_000 });
  if (options.confirmationCheckbox) {
    const resourceOption = modal
      .locator('.ant-checkbox-wrapper, label')
      .filter({ hasText: options.confirmationCheckbox })
      .first();
    if (await resourceOption.isVisible().catch(() => false)) {
      const input = resourceOption.locator('input[type="checkbox"]').first();
      const isChecked = await input.isChecked().catch(async () => (
        await resourceOption.locator('.ant-checkbox-checked, input:checked').count()
      ) > 0);
      if (!isChecked) await resourceOption.click({ force: true });
      await expect.poll(async () => (
        await input.isChecked().catch(async () => (
          await resourceOption.locator('.ant-checkbox-checked, input:checked').count()
        ) > 0)
      ), { timeout: 5_000 }).toBe(true);
    }
  }
  const acknowledgement = modal.locator('.ant-checkbox-wrapper, label')
    .filter({ hasText: /확인했습니다\.?|동의/ })
    .first();
  if (await acknowledgement.isVisible().catch(() => false)) {
    const input = acknowledgement.locator('input[type="checkbox"]').first();
    if (!await input.isChecked().catch(() => false)) {
      await acknowledgement.click();
    }
    await expect.poll(async () => (
      await input.isChecked().catch(async () => (
        await acknowledgement.locator('.ant-checkbox-checked, input:checked').count()
      ) > 0)
    ), { timeout: 5_000 }).toBe(true);
  }
  const confirm = modal.getByRole('button', { name: /^(삭제|해지|Delete|Release|확인|OK)$/i }).last();
  await expect(confirm).toBeEnabled({ timeout: 10_000 });
  await confirm.click();
  return modal;
}

async function deleteRow(
  page: Page,
  row: Locator,
  resourceName: string,
  options: DeleteResourceOptions,
): Promise<void> {
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'DELETE'
    && /\/v1\/contrabass\/(?:api|admin)\//.test(response.url())
  ), { timeout: 10_000 }).catch(() => undefined);
  await openDeleteModal(page, row, resourceName);
  const modal = await confirmDelete(page, resourceName, options);
  const response = await responsePromise;
  if (response) await assertContrabassResponse(response, `[삭제] ${resourceName}`);
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

export async function deleteListResource(
  page: Page,
  path: string,
  name: string,
  options: DeleteResourceOptions = {},
): Promise<void> {
  const openList = async () => {
    await page.goto(path, { waitUntil: 'domcontentloaded' });
    await waitForContrabassReady(page);
    await waitForContrabassListReady(page);
  };

  await openList();
  const row = await optionalRow(page, name);
  if (!row) {
    return;
  }
  await deleteRow(page, row, name, options);

  await expect.poll(async () => {
    await openList();
    return Boolean(await optionalRow(page, name));
  }, { timeout: 5 * 60_000, intervals: [1_000, 2_000, 5_000, 10_000] }).toBe(false);
}

async function openParentDetailTab(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
): Promise<boolean> {
  await page.goto(listPath, { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  await waitForContrabassListReady(page);
  const parentRow = await optionalRow(page, parentName);
  if (!parentRow) return false;
  const detailLink = parentRow.getByRole('link', { name: parentName, exact: true }).first();
  if (await detailLink.isVisible().catch(() => false)) await detailLink.click();
  else await parentRow.getByText(parentName, { exact: true }).first().click();
  const tab = page.getByRole('tab', { name: tabName }).first();
  await expect(tab).toBeVisible({ timeout: 15_000 });
  await tab.click();
  await waitForContrabassListReady(page);
  return true;
}

const ROUTER_IP_TAB = /IP 대역|IP Range|인터페이스|Interface/;
const ROUTER_HA_PORT = /^HA\s*port\b/i;
const ROUTER_HA_SUBNET = /^HA\s*subnet\b/i;

async function clearSearch(page: Page): Promise<void> {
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

async function openRouterIpRangeTab(page: Page, routerName: string): Promise<boolean> {
  if (!await openParentDetailTab(page, '/contrabass/network/router', routerName, ROUTER_IP_TAB)) return false;
  await clearSearch(page);
  await expect(page.getByRole('button', { name: /IP 대역 추가|Add IP/ }).first()).toBeVisible({ timeout: 15_000 });
  await expect.poll(async () => {
    const text = await routerIpRangePanel(page).innerText().catch(() => '');
    return /HA\s*subnet|gw-snet-/i.test(text);
  }, { timeout: 20_000 }).toBe(true);
  return true;
}

function routerIpRangePanel(page: Page): Locator {
  return page.getByRole('tabpanel', { name: /IP 대역|IP Range/ }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').filter({
      has: page.getByRole('button', { name: /IP 대역 추가|Add IP/ }),
    }));
}

function routerIpRangeRows(page: Page): Locator {
  return routerIpRangePanel(page).locator('tbody tr:not(.ant-table-placeholder)');
}

function routerNonHaInterfaceRows(page: Page): Locator {
  return routerIpRangeRows(page)
    .filter({ hasNotText: /HA\s*port/i })
    .filter({ hasNotText: /HA\s*subnet/i });
}

async function routerIpRangeCellTexts(row: Locator): Promise<string[]> {
  const cells = row.locator('td');
  const texts: string[] = [];
  for (let index = 0; index < await cells.count(); index += 1) {
    const text = (await cells.nth(index).innerText()).trim().split('\n')[0]?.trim() ?? '';
    if (text) texts.push(text);
  }
  return texts;
}

async function routerIpRangeSubnet(row: Locator): Promise<string | undefined> {
  return (await routerIpRangeCellTexts(row)).find(text => (
    ROUTER_HA_SUBNET.test(text) || /snet-/i.test(text)
  ));
}

async function isRouterHaInterfaceRow(row: Locator): Promise<boolean> {
  const cells = await routerIpRangeCellTexts(row);
  return cells.some(text => ROUTER_HA_PORT.test(text) || ROUTER_HA_SUBNET.test(text));
}

async function findDetachableRouterInterface(page: Page): Promise<{ row: Locator; subnetName: string } | undefined> {
  const rows = routerNonHaInterfaceRows(page);
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    if (!await row.isVisible().catch(() => false)) continue;
    if (await isRouterHaInterfaceRow(row)) continue;
    const subnetName = await routerIpRangeSubnet(row);
    if (!subnetName || ROUTER_HA_SUBNET.test(subnetName)) continue;
    return { row, subnetName };
  }
}

async function routerIpRangeRowSummary(page: Page): Promise<string> {
  const rows = routerIpRangeRows(page);
  const labels: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const subnet = await routerIpRangeSubnet(rows.nth(index));
    if (subnet) labels.push(subnet);
  }
  return labels.join(', ') || '(서브넷 없음)';
}

/** 라우터 IP 대역 탭에서 서브넷이 HA subnet이 아닌 행만 해제한다. */
export async function detachRouterNonHaInterfaces(page: Page, routerName: string): Promise<void> {
  for (let attempt = 0; attempt < 20; attempt += 1) {
    if (!await openRouterIpRangeTab(page, routerName)) {
      return;
    }
    const target = await findDetachableRouterInterface(page);
    if (!target) {
      const summary = await routerIpRangeRowSummary(page);
      if (/gw-snet-/i.test(summary)) {
        throw new Error(`[삭제] 라우터 "${routerName}"에 비HA 서브넷이 남아 있는데 해제하지 못했습니다: ${summary}`);
      }
      if (summary === '(서브넷 없음)') {
        throw new Error(`[삭제] 라우터 "${routerName}" IP 대역 탭에서 서브넷을 읽지 못했습니다.`);
      }
      return;
    }

    await deleteRow(page, target.row, target.subnetName, {});

    await expect.poll(async () => {
      if (!await openRouterIpRangeTab(page, routerName)) return false;
      const remaining = routerIpRangeRows(page);
      for (let index = 0; index < await remaining.count(); index += 1) {
        const row = remaining.nth(index);
        if (!await row.isVisible().catch(() => false)) continue;
        if ((await routerIpRangeSubnet(row)) === target.subnetName) return true;
      }
      return false;
    }, { timeout: 60_000, intervals: [1_000, 2_000, 5_000] }).toBe(false);
  }
  throw new Error(`[삭제] 라우터 "${routerName}" 비HA IP 대역 해제가 끝나지 않았습니다.`);
}

export async function deleteDetailTabResource(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
  resourceName: string,
): Promise<void> {
  if (!await openParentDetailTab(page, listPath, parentName, tabName)) {
    return;
  }
  const row = await optionalRow(page, resourceName);
  if (!row) {
    return;
  }
  await deleteRow(page, row, resourceName, {});

  await expect.poll(async () => {
    if (!await openParentDetailTab(page, listPath, parentName, tabName)) return false;
    return Boolean(await optionalRow(page, resourceName));
  }, { timeout: 5 * 60_000, intervals: [1_000, 2_000, 5_000, 10_000] }).toBe(false);
}

export type SubnetConfiguration = {
  cidr: string;
  gatewayIp: string;
  dhcpEnabled: boolean;
  allocationPool?: { start: string; end: string };
  dnsNameservers?: string[];
};

export type NetworkPortConfiguration = {
  networkName: string;
  subnetName: string;
  portName: string;
  description: string;
  securityGroupName?: string;
  /** DHCP가 꺼진 STATIC 서브넷은 기획서 CONT-05_01_14의 '사용자 지정' + 고정 IP가 필요하다. */
  fixedIp?: string;
};

async function setCheckbox(
  page: Page,
  value: string,
  targetChecked: boolean,
): Promise<void> {
  const checkbox = page.locator(`input[type="checkbox"][value="${value}"]`);
  if ((await checkbox.isChecked().catch(() => false)) !== targetChecked) {
    await checkbox.click({ force: true });
  }
}

export async function createInternalNetwork(
  page: Page,
  networkName: string,
): Promise<void> {
  await page.goto('/contrabass/network/network/create', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  const projectRadio = page.locator('input[type="radio"][value="project"]');
  await expect(projectRadio).toBeVisible({ timeout: 20_000 });
  await projectRadio.check();
  await expect(projectRadio).toBeChecked();

  await page.locator('#name').fill(networkName);
  const mtuInput = page.locator('#mtu');
  if (await mtuInput.count()) await mtuInput.fill('1450');
  await setCheckbox(page, 'shared', true);
  await setCheckbox(page, 'routerExternal', false);
  await setCheckbox(page, 'portSecurityEnabled', true);
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/networks(?:\?|$)/.test(url),
    `세그먼트 ${networkName} 생성`,
  );

  await page.goto('/contrabass/network/network', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  await findTableRow(page, networkName);
}

async function setToggle(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  enabled: boolean,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item, .ant-row').filter({ hasText: label }).first();
  await expect(item).toBeVisible({ timeout: 10_000 });
  const switchControl = item.getByRole('switch').first();
  const control = (await switchControl.count()) > 0
    ? switchControl
    : item.locator('input[type="checkbox"]').first();
  await expect(control).toBeVisible({ timeout: 10_000 });
  const checked = (await control.getAttribute('aria-checked')) === 'true'
    || await control.isChecked().catch(() => false);
  if (checked !== enabled) await control.click();
}

async function fillFormValue(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  value: string,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
  const input = item.locator('input').first();
  await expect(input).toBeVisible({ timeout: 10_000 });
  await input.fill(value);
}

export async function createSubnet(
  page: Page,
  networkName: string,
  subnetName: string,
  configuration: SubnetConfiguration,
): Promise<void> {
  await page.goto('/contrabass/network/network', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  const networkRow = await findTableRow(page, networkName);
  const [, detailResponse] = await Promise.all([
    page.waitForURL(/\/contrabass\/network\/network\/[^/?]+(?:\?.*)?$/),
    page.waitForResponse(response => response.request().method() === 'GET'
      && /\/network\/networks\/[^/?]+(?:\?.*)?$/.test(response.url())),
    networkRow.getByRole('link', { name: networkName, exact: true }).click(),
  ]);
  expect(detailResponse.ok(), `세그먼트 상세 HTTP ${detailResponse.status()}`).toBeTruthy();

  const subnetTab = page.getByRole('tab', { name: /서브넷|Subnet/, exact: true });
  await subnetTab.click();
  await expect(subnetTab).toHaveAttribute('aria-selected', 'true');
  const subnetPanel = page.getByRole('tabpanel', { name: /서브넷|Subnet/ });
  await expect(subnetPanel).toBeVisible({ timeout: 10_000 });
  const createButton = subnetPanel.getByRole('button', { name: /생성|Create|Add/ }).first();
  await expect(createButton).toBeEnabled();
  await createButton.click();

  const form = await waitForCreateSurface(page, /서브넷 생성|Create Subnet/);
  const nameInput = form.locator('#name, #subnetName, input[placeholder*="서브넷"], input[placeholder*="이름"]').first();
  await expect(nameInput).toBeVisible({ timeout: 10_000 });
  await nameInput.fill(subnetName);
  const cidrInput = form.locator('#cidr, input[placeholder*="CIDR"], input[placeholder*="192."], input[placeholder*="172."]').first();
  await expect(cidrInput).toBeVisible({ timeout: 10_000 });
  await cidrInput.fill(configuration.cidr);
  await setToggle(form, /게이트웨이/, true);
  await fillFormValue(form, /게이트웨이 IP|Gateway IP/, configuration.gatewayIp);
  await setToggle(form, /DHCP/, configuration.dhcpEnabled);

  if (configuration.dhcpEnabled) {
    if (!configuration.allocationPool || !configuration.dnsNameservers?.length) {
      throw new Error(`DHCP 서브넷 ${subnetName}에 할당 풀과 DNS 설정이 필요합니다.`);
    }
    const allocationPool = form.locator('.ant-form-item, .form-item').filter({ hasText: /할당 풀|Allocation Pool/ }).first();
    await expect(allocationPool).toBeVisible({ timeout: 10_000 });
    const poolInput = form.getByPlaceholder('IP, IP 형식을 입력해 주세요.', { exact: true });
    await expect(poolInput).toBeVisible({ timeout: 10_000 });
    await poolInput.fill(`${configuration.allocationPool.start},${configuration.allocationPool.end}`);

    const dns = form.locator('.ant-form-item, .form-item').filter({ hasText: /DNS/ }).first();
    await expect(dns).toBeVisible({ timeout: 10_000 });
    const dnsInput = form.getByPlaceholder('DNS를 입력해 주세요.', { exact: true });
    await expect(dnsInput).toBeVisible({ timeout: 10_000 });
    await dnsInput.fill(configuration.dnsNameservers[0]);
  }
  const subnetResponsePromise = page.waitForResponse(response => response.request().method() === 'POST'
    && /\/network\/subnets(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  // 서브넷 생성은 모달이 아닌 페이지 하단 고정 버튼으로 제출된다.
  // DNS 입력 포커스를 해제한 뒤 버튼이 실제로 동작 가능한 위치에 있는지 확인한다.
  await page.keyboard.press('Tab');
  await clickCreateSubmitInSurface(form);
  await assertContrabassResponse(await subnetResponsePromise, `서브넷 ${subnetName} 생성`);
  // 생성 완료 후 상세 화면은 기본 탭으로 복귀하므로 서브넷 탭을 다시 연다.
  const updatedSubnetPanel = page.getByRole('tabpanel', { name: /서브넷|Subnet/ });
  const subnetRow = updatedSubnetPanel.locator('tbody tr').filter({ hasText: subnetName });
  await expect.poll(async () => {
    if (await subnetTab.getAttribute('aria-selected') !== 'true') {
      await subnetTab.click();
    }
    return subnetRow.count();
  }, { timeout: 20_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}

export async function connectSubnetToRouter(
  page: Page,
  routerName: string,
  networkName: string,
  subnetName: string,
): Promise<void> {
  await page.goto('/contrabass/network/router', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  const routerRow = page.locator('tbody tr').filter({ hasText: routerName }).first();
  await expect(routerRow).toBeVisible({ timeout: 20_000 });
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/),
    routerRow.getByRole('link', { name: routerName, exact: true }).click(),
  ]);

  const ipRangeTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await ipRangeTab.click();
  const panel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  const addButton = panel.getByRole('button', { name: /IP 대역 추가|대역 추가|추가|Add/ }).first();
  const [, networksResponse] = await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+\/ip-range-add(?:\?.*)?$/),
    page.waitForResponse(response => response.request().method() === 'GET'
      && /\/network\/networks\/router(?:\?|$)/.test(response.url())),
    addButton.click(),
  ]);
  expect(networksResponse.ok(), `연결 가능 세그먼트 목록 HTTP ${networksResponse.status()}`).toBeTruthy();

  const networkSearch = page.getByPlaceholder('항목 이름 또는 값을 입력해 주세요.').first();
  await networkSearch.fill(networkName);
  await networkSearch.press('Enter');
  const networkRow = page.locator('tbody tr').filter({ hasText: networkName }).first();
  await expect(networkRow).toBeVisible({ timeout: 15_000 });
  await networkRow.locator('.ant-radio-wrapper').click();
  const subnetRow = page.locator('tbody tr').filter({ hasText: subnetName }).first();
  await expect(subnetRow).toBeVisible({ timeout: 15_000 });
  await subnetRow.locator('.ant-radio-wrapper').click();

  const responsePromise = page.waitForResponse(response => response.request().method() === 'PUT'
    && /\/network\/routers\/[^/]+\/add-router-interface(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  await page.getByRole('button', { name: /추가|Add/, exact: true }).last().click();
  const response = await responsePromise;
  await assertContrabassResponse(response, `라우터 ${routerName} 인터페이스 ${subnetName} 연결`);

  await page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/, { timeout: 20_000 });
  const updatedTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await updatedTab.click();
  const updatedPanel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  await expect.poll(async () => (
    await updatedPanel.getByText(networkName, { exact: true }).count()
    + await updatedPanel.getByText(subnetName, { exact: true }).count()
  ), { timeout: 20_000 }).toBeGreaterThan(0);
}

async function openNetworkDetail(page: Page, networkName: string): Promise<void> {
  await page.goto('/contrabass/network/network', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page);
  const networkRow = await findTableRow(page, networkName);
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/network\/[^/?]+(?:\?.*)?$/),
    networkRow.getByRole('link', { name: networkName, exact: true }).click(),
  ]);
}

async function selectRadioByText(root: Page | Locator, text: RegExp): Promise<void> {
  // Ant Design은 label과 input이 둘 다 '자동 할당'으로 잡혀 .or()가 strict mode에 걸린다.
  const radio = root.locator('.ant-radio-wrapper').filter({ hasText: text }).first();
  await expect(radio).toBeVisible({ timeout: 10_000 });
  await radio.click();
}

export async function createNetworkPort(
  page: Page,
  configuration: NetworkPortConfiguration,
): Promise<void> {
  const securityGroupName = configuration.securityGroupName ?? 'default';
  await openNetworkDetail(page, configuration.networkName);

  const portTab = page.getByRole('tab', { name: /포트|Port/ }).first();
  await expect(portTab).toBeVisible({ timeout: 10_000 });
  await portTab.click();
  await expect(portTab).toHaveAttribute('aria-selected', 'true');
  await clickListCreate(page);

  // CONT-05_01_14: 모달이 아니라 세그먼트 상세에서 이동하는 전체 페이지.
  const surface = await waitForCreateSurface(page, /포트 생성|Create Port/);
  await waitForContrabassReady(page);

  await fillPlaceholder(surface, /이름을 입력해 주세요/, configuration.portName);
  const descriptionInput = surface.getByPlaceholder(/설명을 입력해 주세요/).first();
  if (await descriptionInput.isVisible().catch(() => false)) {
    await descriptionInput.fill(configuration.description);
  }

  await selectRadioByText(surface, /^자동 할당$|^Auto Assign$/);
  await selectRadioByText(surface, /^일반$|^Normal$/);

  if (configuration.fixedIp) {
    // CONT-05_01_14 (26.4.7): 사용자 지정은 서브넷 드롭다운을 숨기고 고정 IP 입력만 연다.
    const ipCustom = surface.locator('.ant-radio-wrapper')
      .filter({ hasText: /^사용자 지정$|^Custom$/ })
      .last();
    await expect(ipCustom).toBeVisible({ timeout: 10_000 });
    await ipCustom.click();
    const fixedIpInput = surface.locator('.ant-form-item, .form-item').filter({ hasText: /^고정 IP/ }).locator('input').first()
      .or(surface.getByPlaceholder(/고정 IP를 입력해 주세요|고정 IP/).first());
    await expect(fixedIpInput).toBeEnabled({ timeout: 10_000 });
    await fixedIpInput.fill(configuration.fixedIp);
  } else {
    await selectRadioByText(surface, /서브넷 선택|Select Subnet/);
    await selectByLabel(surface, /^서브넷$|Subnet/, configuration.subnetName);
  }

  await setToggle(surface, /포트 보안|Port Security/, true);
  await selectByLabel(surface, /보안 그룹|Security Group/, securityGroupName);

  await submitCreateForm(
    page,
    surface,
    (url, method) => method === 'POST' && /\/network\/ports(?:\?|$)/.test(url),
    `포트 ${configuration.portName} 생성`,
  );

  await expect.poll(async () => {
    if (await portTab.isVisible().catch(() => false)
      && await portTab.getAttribute('aria-selected') !== 'true') {
      await portTab.click();
    }
    return page.locator('tbody tr').filter({ hasText: configuration.portName }).count();
  }, { timeout: 30_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}
