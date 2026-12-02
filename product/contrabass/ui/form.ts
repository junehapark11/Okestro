import {
  expect,
  type Locator,
  type Page,
  type Response,
} from '@playwright/test';
import { debugApi } from '../../../common/logging/contrabass-run-log';
import { waitForContrabassReads } from '../support/api-activity';
import { withContrabassAuthRetry } from '../support/session-retry';
import { assertContrabassResponse } from './screen';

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

/** 가상 스크롤을 사용하는 Ant Select에서도 표시 이름으로 옵션을 선택한다. */
export async function selectDropdownOption(
  selector: Locator,
  option: string | RegExp,
): Promise<void> {
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = selector.page();
  const dropdown = page.locator('.ant-select-dropdown:visible').last();
  await expect(dropdown).toBeVisible({ timeout: 10_000 });
  const holder = dropdown.locator('.rc-virtual-list-holder').first();

  for (let attempt = 0; attempt < 40; attempt += 1) {
    const roleOption = dropdown.getByRole('option', { name: option }).first();
    if (await roleOption.isVisible().catch(() => false)) {
      await roleOption.click();
      await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
      return;
    }

    const fallbackOption = dropdown
      .locator('.ant-select-item-option')
      .filter({ hasText: option })
      .first();
    if (await fallbackOption.isVisible().catch(() => false)) {
      await fallbackOption.click();
      await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
      return;
    }
    if (await holder.isVisible().catch(() => false)) {
      await holder.evaluate((element: HTMLElement) => {
        element.scrollTop = Math.min(
          element.scrollTop + Math.max(element.clientHeight - 32, 32),
          element.scrollHeight,
        );
      });
    } else {
      await page.keyboard.press('ArrowDown');
    }
    await page.waitForTimeout(100);
  }

  throw new Error(`드롭다운 옵션을 찾지 못했습니다: ${String(option)}`);
}

/** 현재 보이는 확인 팝업의 확인 버튼을 누르고 닫힘까지 기다린다. */
export async function confirmVisibleModal(
  page: Page,
  buttonName: string | RegExp = /확인|Confirm|OK/,
): Promise<void> {
  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const button = modal.getByRole('button', { name: buttonName }).last();
  await expect(button).toBeVisible({ timeout: 10_000 });
  await expect(button).toBeEnabled();
  await button.click();
  await expect(modal).toBeHidden({ timeout: 30_000 });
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
  // 표 안 이름 칸도 버튼(ant-btn link)이라, "생성"이 들어간 아무 버튼을 찾으면 행을 눌러 상세로 들어갈 수 있다.
  // 표(tbody) 밖에 있고 이름이 "생성"/"Create"뿐인 버튼(+·아이콘 이름 접두 허용)만 누른다.
  // "볼륨 생성"처럼 이름이 긴 화면은 표 밖 버튼에 한해 넓은 조건으로 한 번 더 찾는다.
  const outsideTable = page.locator('button:not(tbody button)');
  const exact = page.getByRole('button', { name: /^(?:\+|plus|add)?\s*(?:생성|Create)$/i })
    .and(outsideTable)
    .filter({ visible: true })
    .first();
  const loose = page.getByRole('button', { name: /생성|Create/i })
    .and(outsideTable)
    .filter({ visible: true })
    .first();
  const create = await exact.waitFor({ state: 'visible', timeout: 15_000 }).then(() => exact, () => loose);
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

/**
 * surface 안의 제출 `생성`/`Create`/`확인`만 클릭한다. 목록 `+ 생성`은 제외.
 * waitForReads: 제출 직전 조회 대기. 응답 감시를 먼저 등록하는 호출부는 감시 전에 직접 기다리고 false로 넘긴다
 * (같은 조회를 두 번 기다려 응답 제한 시간을 쓰지 않게).
 */
export async function clickCreateSubmitInSurface(
  surface: Locator,
  { waitForReads = true }: { waitForReads?: boolean } = {},
): Promise<void> {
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
  // 폼이 필수 항목(프로젝트 등)을 채우는 조회가 끝나기 전에 누르지 않는다.
  if (waitForReads) await waitForContrabassReads(surface.page());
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
  timeout = 30_000,
): Promise<Response> {
  return withContrabassAuthRetry(page, async () => {
    // 조회 대기를 응답 감시보다 먼저 끝낸다. 그래야 POST 응답 제한 시간이 조회 대기에 쓰이지 않는다.
    await waitForContrabassReads(page);
    const responsePromise = page.waitForResponse(
      response => matcher(response.url(), response.request().method()),
      { timeout },
    );
    const [response] = await Promise.all([
      responsePromise,
      clickCreateSubmitInSurface(surface, { waitForReads: false }),
    ]);
    const payload = await assertContrabassResponse(response, label);
    debugApi(response.request().method(), response.url(), response.status(), payload);
    return response;
  });
}

export function pageCreateSurface(page: Page): Locator {
  // 전체 페이지형 생성 화면의 제출 버튼은 본문 밖의 고정 footer에 렌더링될 수 있다.
  // 정확한 `생성`/`Create` 버튼만 고르는 submit helper에 body 전체를 전달한다.
  return page.locator('body');
}

const FORM_SELECTION_TIMEOUT_MS = 60_000;

/** 인스턴스와 볼륨 생성 화면에서 사용하는 로딩 대기와 표 선택. */
export class ResourceForm {
  protected readonly surface: Locator;

  constructor(protected readonly page: Page) {
    this.surface = pageCreateSurface(page);
  }

  async waitForFormReady(): Promise<void> {
    await this.surface.evaluate(() => new Promise<void>(resolve => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    }));
    const loadingControls = this.surface
      .locator('.ant-spin-spinning, .ant-spin-blur, .ant-select-loading').filter({ visible: true });
    await expect(loadingControls, '비동기 입력 항목 로딩 완료').toHaveCount(0, { timeout: 120_000 });
  }

  resourceTable(columnHeader: string | RegExp): Locator {
    return this.surface
      .locator('.ant-table-wrapper, .ant-pro-table')
      .filter({ visible: true })
      .filter({ has: this.page.getByRole('columnheader', { name: columnHeader }) })
      .first();
  }

  async searchAndSelectRow(
    root: Locator,
    search: Locator,
    name: string,
    resourceLabel: string,
  ): Promise<Locator> {
    await this.waitForFormReady();
    const row = root.getByRole('row').filter({ has: this.page.getByText(name, { exact: true }) }).first();
    if (resourceLabel === '이미지' || !await row.isVisible()) {
      await expect(search, `${resourceLabel} 검색 입력`).toBeVisible({ timeout: FORM_SELECTION_TIMEOUT_MS });
      await expect(search).toBeEnabled();
      const maxAttempts = resourceLabel === '이미지' ? 2 : 1;
      for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
        await search.click();
        await search.fill('');
        await search.fill(name);
        await expect(search).toHaveValue(name);
        await search.press('Enter');
        try {
          await expect(row, `${resourceLabel} ${name} 검색 결과`).toBeVisible({ timeout: FORM_SELECTION_TIMEOUT_MS });
          break;
        } catch (error) {
          if (attempt === maxAttempts || this.page.isClosed()) throw error;
          console.warn(`[리소스 폼] ${name} 이미지 검색 결과가 없어 입력을 다시 적용합니다.`);
          await this.waitForFormReady();
        }
      }
    }
    await this.selectRowControl(row, resourceLabel, name);
    return row;
  }

  async selectRowControl(
    row: Locator,
    resourceLabel: string,
    name: string,
  ): Promise<void> {
    const semantic = row.getByRole('radio').or(row.getByRole('checkbox')).first();
    const control = await semantic.count() ? semantic : row.getByLabel('', { exact: true }).first();
    await expect(control, `${resourceLabel} ${name} 선택 컨트롤`).toBeEnabled();
    if (await control.isChecked()) return;
    const candidates = [control, control.locator('xpath=ancestor::label[1]'), row.getByRole('cell').first()];
    for (const candidate of candidates) {
      if (!await candidate.isVisible()) continue;
      try {
        await candidate.click({ timeout: 5_000 });
        await expect.poll(async () => await control.isChecked()
          || await row.getAttribute('aria-selected') === 'true'
          || /ant-table-row-selected/.test(await row.getAttribute('class') ?? '')
          || await row.locator('.ant-checkbox-checked').count() > 0,
        { timeout: 2_000, intervals: [50, 100, 250] }).toBe(true);
        return;
      } catch (error) {
        if (this.page.isClosed()) throw error;
      }
    }
    await expect(control, `${resourceLabel} ${name}: 라디오·라벨·선택 셀 클릭 후에도 선택되지 않았습니다.`).toBeChecked();
  }
}
