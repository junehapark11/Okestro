import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import { loginGuestConsole, waitForGuestConsoleText } from '../../support/console';
import { TEST_ENV } from '../../support/env';
import { assertContrabassResponse, waitForContrabassReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassList, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction, waitForTableStatus } from '../../ui/table';
import { clickListCreate, pageCreateSurface, selectByLabel, submitCreateForm } from '../../ui/form';

export const LB_LIST_CANDIDATES = [
  '/contrabass/network/load-balancer',
  '/contrabass/network/loadbalancer',
  '/contrabass/vpc/load-balancer',
  '/contrabass/vpc/loadbalancer',
  '/contrabass/network/octavia',
  '/contrabass/octavia',
  '/contrabass/load-balancer',
  '/contrabass/loadbalancer',
];

const resolvedPaths = new Map<string, string>();

async function hasPermissionAlert(page: Page): Promise<boolean> {
  return page.getByText(/권한이 없습니다/).first().isVisible().catch(() => false);
}

async function dismissPermissionAlert(page: Page): Promise<void> {
  if (!await hasPermissionAlert(page)) return;
  const ok = page.locator('.ant-modal:visible, [role="dialog"]').getByRole('button', { name: '확인', exact: true }).last();
  if (await isVisibleSoon(ok, 1_000)) {
    await ok.click();
    await page.waitForTimeout(300);
  }
}

async function listLooksReady(page: Page): Promise<boolean> {
  if (await hasPermissionAlert(page)) return false;
  const create = page.getByRole('button', { name: /생성|Create/ }).first();
  const table = page.locator('table, .ant-table').first();
  return (
    await create.isVisible().catch(() => false)
    || await table.isVisible().catch(() => false)
  );
}

export async function resolveContrabassListPath(
  page: Page,
  candidates: string[],
  expectedProject?: string,
): Promise<string> {
  const cacheKey = candidates.join('|');
  const cached = resolvedPaths.get(cacheKey);
  if (cached) {
    await openContrabassList(page, cached, expectedProject);
    return cached;
  }

  const connectionCheck = page.getByText(/접속 정보를 확인하고 있습니다/).first();
  for (const path of candidates) {
    await page.goto(path, { waitUntil: 'domcontentloaded' });
    /*
     * 주소 이동은 새로고침이라 "접속 정보를 확인하고 있습니다" 화면이 뜬다.
     * 화면이 뜨기 직전에 확인하면 끝난 것으로 착각하므로, 뜨는지 잠깐 기다린 뒤 사라질 때까지 기다린다.
     */
    await connectionCheck.waitFor({ state: 'visible', timeout: 3_000 }).catch(() => undefined);
    await connectionCheck.waitFor({ state: 'hidden', timeout: 120_000 }).catch(() => undefined);
    await waitForContrabassReady(page).catch(() => undefined);
    await dismissPermissionAlert(page);
    if (await hasPermissionAlert(page)) continue;
    const ready = await expect.poll(() => listLooksReady(page), { timeout: 15_000, intervals: [500, 1_000] })
      .toBe(true).then(() => true).catch(() => false);
    if (!ready) continue;
    await waitForContrabassReady(page, expectedProject);
    if (await listLooksReady(page)) {
      const pathname = new URL(page.url()).pathname.replace(/\/$/, '') || path;
      resolvedPaths.set(cacheKey, pathname);
      return pathname;
    }
  }

  throw new Error(`목록 화면을 찾지 못했습니다: ${candidates.join(', ')}`);
}

export async function openInstanceList(
  page: Page,
  expectedProject?: string,
): Promise<string> {
  // 다른 nova 시나리오와 같이 왼쪽 메뉴로 이동한다(새로고침 없음).
  await openContrabassMenuList(page, CONTRABASS_MENU.instance, expectedProject);
  return CONTRABASS_MENU.instance.pathPrefix;
}

export async function openLoadBalancerList(
  page: Page,
  expectedProject?: string,
): Promise<string> {
  const cacheKey = 'lb-list';
  const cached = resolvedPaths.get(cacheKey);
  if (cached) {
    await openContrabassList(page, cached, expectedProject);
    await dismissPermissionAlert(page);
    if (await listLooksReady(page)) return cached;
  }

  await dismissPermissionAlert(page);
  await openMenuGroup(page, 'VPC');
  for (const menuName of ['로드밸런서', '로드 밸런서', 'Load Balancer', 'LBaaS']) {
    try {
      await clickMenuItem(page, menuName, false);
      await dismissPermissionAlert(page);
      await waitForContrabassReady(page, expectedProject);
      if (await listLooksReady(page)) {
        const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
        resolvedPaths.set(cacheKey, pathname);
        return pathname;
      }
    } catch {
      await dismissPermissionAlert(page);
    }
  }

  return resolveContrabassListPath(page, LB_LIST_CANDIDATES, expectedProject);
}

function formItemByExactLabel(
  root: Page | Locator,
  label: RegExp,
): Locator {
  return root.locator('.ant-form-item, .form-item').filter({
    has: root.locator('.ant-form-item-label, label').filter({ hasText: label }),
  }).first();
}

async function isVisibleSoon(locator: Locator, timeout = 800): Promise<boolean> {
  return locator.isVisible({ timeout }).catch(() => false);
}

function isImageSearchPlaceholder(value: string | null): boolean {
  return Boolean(value && /이미지|Image/i.test(value));
}

async function resourceNameInput(root: Page | Locator): Promise<Locator | undefined> {
  const candidates = [
    root.getByPlaceholder(/^이름을 입력해 주세요/).first(),
    root.locator(
      'input[placeholder*="이름을 입력해 주세요"]:not([placeholder*="이미지"])',
    ).first(),
    root.locator('input#name:not([type="search"]):not([type="checkbox"])').first(),
    root.getByLabel(/^이름\s*\*?$|^Name\s*\*?$/).first(),
    formItemByExactLabel(root, /^(이름|Name)\s*\*?$/)
      .locator('input:not([type="search"]):not([type="checkbox"])')
      .first(),
  ];

  for (const input of candidates) {
    if (!await isVisibleSoon(input, 1_500)) continue;
    const placeholder = await input.getAttribute('placeholder');
    if (isImageSearchPlaceholder(placeholder)) continue;
    return input;
  }

  return undefined;
}

async function waitForCreateForm(page: Page): Promise<void> {
  await expect(page.getByPlaceholder(/^이름을 입력해 주세요/).first()).toBeVisible({
    timeout: 20_000,
  });
}

function submitButton(page: Page): Locator {
  return page.getByRole('button', { name: '저장', exact: true }).last()
    .or(page.getByRole('button', { name: '생성', exact: true }).last())
    .or(page.getByRole('button', { name: 'Create', exact: true }).last());
}

async function clickNextIfEnabled(page: Page): Promise<boolean> {
  const next = page.getByRole('button', { name: /^(다음|Next)$/ }).last();
  if (await isVisibleSoon(next) && await next.isEnabled().catch(() => false)) {
    await next.click();
    await page.waitForTimeout(400);
    return true;
  }
  return false;
}

async function advanceWizardOrReadyToSubmit(page: Page): Promise<boolean> {
  // 마지막 단계 footer에 비활성 `저장`이 미리 있어도, `다음`이 켜져 있으면 계속 진행한다.
  return clickNextIfEnabled(page);
}

async function selectIfPresent(
  root: Page | Locator,
  label: RegExp,
  option: string | RegExp,
): Promise<boolean> {
  const item = formItemByExactLabel(root, label);
  const combobox = item
    .getByRole('combobox')
    .or(item.locator('.ant-select-selector'))
    .first();
  if (!await isVisibleSoon(combobox)) return false;
  try {
    await selectByLabel(root, label, option);
    return true;
  } catch {
    return false;
  }
}

async function fillResourceName(root: Page | Locator, name: string): Promise<boolean> {
  const input = await resourceNameInput(root);
  if (!input) return false;
  await input.click();
  await input.fill(name);
  await expect(input).toHaveValue(name);
  return true;
}

async function selectTableRadioByName(
  page: Page,
  tableHint: RegExp,
  name: string,
): Promise<boolean> {
  const table = page.locator('.ant-table, table').filter({ hasText: tableHint }).first();
  if (!await isVisibleSoon(table, 3_000)) return false;

  const tableCard = page.locator('div').filter({ has: table }).filter({
    has: page.locator('.ant-input-search input, input[placeholder*="항목 이름"], input[placeholder*="Please enter"]'),
  }).last();
  const search = tableCard.locator(
    '.ant-input-search input, input[placeholder*="항목 이름"], input[placeholder*="Please enter"]',
  ).first();
  if (await isVisibleSoon(search, 3_000)) {
    await search.click();
    await search.fill(name);
    await search.press('Enter');
    await page.waitForTimeout(500);
  }

  const row = table.locator('tbody tr').filter({ hasText: name }).first();
  if (!await isVisibleSoon(row, 15_000)) return false;
  const radio = row.getByRole('radio').first().or(row.locator('input[type="radio"]').first());
  if (await isVisibleSoon(radio)) {
    await radio.check({ force: true });
  } else {
    await row.click();
  }
  return true;
}

async function selectImageByName(
  page: Page,
  imageName: string,
): Promise<boolean> {
  const sourceImage = page.getByRole('radio', { name: /^이미지$/ }).first()
    .or(page.locator('.ant-radio-wrapper').filter({ hasText: /^이미지$/ }).first());
  if (await isVisibleSoon(sourceImage)) {
    await sourceImage.click();
  }
  return selectTableRadioByName(page, /디스크 포맷|공유 범위/, imageName);
}

async function selectFlavorByName(
  page: Page,
  flavorName: string,
): Promise<boolean> {
  return selectTableRadioByName(page, /가상 CPU|가상 메모리/, flavorName);
}

async function fillVolumeSize(page: Page, size: string): Promise<boolean> {
  const row = page.locator('div, .ant-row, .ant-form-item, .form-item').filter({
    hasText: /볼륨 크기/,
  }).filter({
    has: page.locator('.ant-input-number, input[role="spinbutton"], input'),
  }).last();
  const input = row.locator('.ant-input-number input, input[role="spinbutton"], input:not([type="checkbox"]):not([type="radio"]):not([type="search"])').last();
  if (!await isVisibleSoon(input)) return false;
  await input.click();
  await input.fill(size);
  return true;
}

async function clickWizardAdd(page: Page, name: RegExp): Promise<boolean> {
  const candidates = [
    page.getByRole('button', { name }),
    page.getByRole('link', { name }),
    page.getByText(name),
    page.locator('a, button, span, div').filter({ hasText: name }),
  ];
  for (const locator of candidates) {
    const target = locator.first();
    if (!await isVisibleSoon(target, 500)) continue;
    await target.click();
    await page.waitForTimeout(400);
    return true;
  }
  return false;
}

async function confirmVisibleDialog(page: Page): Promise<void> {
  const dialog = page.locator('.ant-modal:visible, .ant-drawer:visible').last();
  if (!await isVisibleSoon(dialog)) return;
  const confirm = dialog.getByRole('button', { name: /확인|추가|선택|OK/ }).last();
  if (await isVisibleSoon(confirm) && await confirm.isEnabled().catch(() => false)) {
    await confirm.click();
    await page.waitForTimeout(400);
  }
}

async function selectRowRadio(
  root: Page | Locator,
  name: string,
): Promise<boolean> {
  const row = root.locator('tbody tr').filter({ hasText: name }).first();
  if (!await isVisibleSoon(row, 15_000)) return false;
  const radio = row.locator('.ant-radio-wrapper, input[type="radio"]').first();
  if (await isVisibleSoon(radio)) {
    await radio.click();
  } else {
    await row.click();
  }
  return true;
}

async function waitDialogTableReady(root: Page | Locator): Promise<void> {
  await expect.poll(async () => {
    const spinning = await root.locator('.ant-spin-spinning, .ant-spin-blur').count();
    if (spinning > 0) return false;
    const rows = await root.locator('tbody tr').count();
    const empty = await root.getByText(/데이터가 없습니다/).isVisible().catch(() => false);
    return rows > 0 || empty;
  }, { timeout: 20_000, intervals: [250, 500, 1_000] }).toBe(true);
}

async function searchDialogTable(root: Page | Locator, name: string): Promise<void> {
  const search = root.locator(
    '.ant-input-search input, input[placeholder*="항목 이름"], input[placeholder*="Please enter"]',
  ).first();
  if (!await isVisibleSoon(search, 5_000)) return;
  await search.click();
  await search.fill('');
  await search.fill(name);
  const searchButton = root.locator('.ant-input-search-button').first()
    .or(root.getByRole('button', { name: /조회|검색/ }).first());
  if (await isVisibleSoon(searchButton, 800)) {
    await searchButton.click();
  } else {
    await search.press('Enter');
  }
  await waitDialogTableReady(root);
}

const SEGMENT_DIALOG_ATTEMPTS = 3;

async function addInstanceNetwork(
  page: Page,
  networkName: string,
  subnetName: string,
): Promise<boolean> {
  const onSegmentStep = page.getByText('+ 고정 IP 추가').first()
    .or(page.getByText(/고정 IP 추가/).first());
  if (!await isVisibleSoon(onSegmentStep, 1_500)) return false;

  const assigned = page.locator('tbody tr').filter({ hasText: networkName }).first();
  const dialog = page.locator('.ant-modal:visible, .ant-drawer:visible').last();

  for (let attempt = 1; ; attempt += 1) {
    if (await isVisibleSoon(assigned, 800)) return true;
    try {
      await onSegmentStep.click();
      await fillSegmentDialog(page, dialog, networkName, subnetName);
      return true;
    } catch (error) {
      if (attempt >= SEGMENT_DIALOG_ATTEMPTS) throw error;
      const message = error instanceof Error ? error.message : String(error);
      console.log(` >> 세그먼트 설정 창이 닫혔거나 완료되지 않아 다시 시도 (${attempt + 1}/${SEGMENT_DIALOG_ATTEMPTS}): ${message.split('\n')[0]}`);
      await closeSegmentDialog(dialog);
    }
  }
}

/** 세그먼트 설정 창이 남아 있으면 취소로 닫는다. 다시 시도하기 전에 표 행 검색이 창 안을 잡지 않게 한다. */
async function closeSegmentDialog(dialog: Locator): Promise<void> {
  if (!await dialog.isVisible().catch(() => false)) return;
  const cancel = dialog.getByRole('button', { name: /취소|Cancel/ }).last();
  if (await cancel.isVisible().catch(() => false)) await cancel.click();
  await expect(dialog).toBeHidden({ timeout: 10_000 });
}

async function fillSegmentDialog(
  page: Page,
  dialog: Locator,
  networkName: string,
  subnetName: string,
): Promise<void> {
  await expect(dialog, '세그먼트 설정 모달').toBeVisible({ timeout: 10_000 });

  // 'div'까지 후보로 두면 모달 전체를 감싼 div(tabindex=0)가 잡혀 그 가운데를 누르다 모달이 닫힌 적이 있다.
  // 라디오만 찾아, 이미 선택돼 있으면(기본값) 누르지 않는다.
  const autoAssign = dialog.locator('.ant-radio-wrapper').filter({ hasText: /세그먼트 내 자동 할당/ }).first();
  if (await isVisibleSoon(autoAssign, 3_000)) {
    const radio = autoAssign.locator('input[type="radio"]').first();
    if (!await radio.isChecked().catch(() => false)) {
      await autoAssign.click();
    }
  }

  await waitDialogTableReady(dialog);
  await searchDialogTable(dialog, networkName);

  if (!await selectRowRadio(dialog, networkName)) {
    const clear = dialog.locator('.anticon-close, .ant-input-clear-icon').first();
    if (await isVisibleSoon(clear, 800)) {
      await clear.click();
      await waitDialogTableReady(dialog);
    }
    if (!await selectRowRadio(dialog, networkName)) {
      throw new Error(`사전조건 DHCP 세그먼트 "${networkName}"를 찾지 못했습니다.`);
    }
  }

  await selectRowRadio(dialog, subnetName).catch(() => undefined);

  const add = dialog.getByRole('button', { name: '추가', exact: true }).last();
  await expect(add).toBeVisible({ timeout: 10_000 });
  await expect(add).toBeEnabled();
  await add.click();

  await expect(
    page.locator('tbody tr').filter({ hasText: networkName }).first(),
    `세그먼트 "${networkName}"가 인스턴스에 추가되지 않았습니다`,
  ).toBeVisible({ timeout: 10_000 });
}

async function addInstanceSecurityGroup(
  page: Page,
  securityGroupName: string,
): Promise<boolean> {
  const checked = page.locator('tbody tr, .ant-checkbox-wrapper, .ant-transfer-list-content-item')
    .filter({ hasText: securityGroupName })
    .first();
  const addVisible = await clickWizardAdd(page, /보안 그룹 추가|Add Security Group/);
  const table = page.locator('.ant-table, table').filter({ hasText: /보안 그룹|Security Group/ }).first();
  if (!addVisible && !await isVisibleSoon(table) && !await isVisibleSoon(checked, 800)) {
    return false;
  }

  const dialog = page.locator('.ant-modal:visible, .ant-drawer:visible').last();
  const root = await isVisibleSoon(dialog) ? dialog : page;
  const search = root.getByPlaceholder(/항목 이름 또는 값을 입력해 주세요|Please enter/).first();
  if (await isVisibleSoon(search, 3_000)) {
    await search.fill(securityGroupName);
    await search.press('Enter');
    await page.waitForTimeout(400);
  }

  const row = root.locator('tbody tr').filter({ hasText: securityGroupName }).first();
  if (await isVisibleSoon(row, 10_000)) {
    const checkbox = row.locator('input[type="checkbox"]').first();
    const radio = row.locator('.ant-radio-wrapper, input[type="radio"]').first();
    if (await isVisibleSoon(checkbox) && !await checkbox.isChecked()) {
      await checkbox.check({ force: true });
    } else if (await isVisibleSoon(radio)) {
      await radio.click();
    } else {
      await row.click();
    }
  } else if (await isVisibleSoon(checked, 3_000)) {
    const box = checked.locator('input[type="checkbox"]').first();
    if (await isVisibleSoon(box) && !await box.isChecked()) {
      await box.check({ force: true });
    } else {
      await checked.click();
    }
  } else {
    throw new Error(`사전조건 보안 그룹 "${securityGroupName}"를 찾지 못했습니다.`);
  }

  await confirmVisibleDialog(page);
  return true;
}

async function fillLabeledInput(
  root: Page | Locator,
  label: RegExp,
  value: string,
): Promise<boolean> {
  const labeled = formItemByExactLabel(root, label)
    .locator('input:not([type="checkbox"]):not([type="radio"]):not([type="search"])')
    .first();
  const loose = root.locator('.ant-form-item, .form-item').filter({ hasText: label })
    .locator('input:not([type="checkbox"]):not([type="radio"]):not([type="search"])')
    .first();
  const input = await isVisibleSoon(labeled, 500) ? labeled : loose;
  if (!await isVisibleSoon(input, 800)) return false;
  const placeholder = await input.getAttribute('placeholder');
  if (placeholder && /항목 이름|Please enter|검색/.test(placeholder)) return false;
  await input.click();
  await input.fill(value);
  return true;
}

async function fillExactLabeledNumber(
  root: Page | Locator,
  label: RegExp,
  value: string,
): Promise<boolean> {
  if (await fillLabeledInput(root, label, value)) return true;

  const heading = root.getByRole('heading', { name: label }).first();
  const fromHeading = heading.locator(
    'xpath=following::input[not(@type="checkbox") and not(@type="radio") and not(@type="search")][1]',
  );
  const named = root.getByLabel(label).first();
  for (const input of [named, fromHeading]) {
    if (!await isVisibleSoon(input, 800)) continue;
    const placeholder = await input.getAttribute('placeholder');
    if (placeholder && /항목 이름|Please enter|검색/.test(placeholder)) continue;
    await input.click();
    await input.fill(value);
    return true;
  }
  return false;
}

async function enableConfigDrive(page: Page): Promise<boolean> {
  const label = /설정 드라이브|설정 디스크|Config Drive|컨피그 드라이브|구성 드라이브/;
  const labelText = page.getByText('설정 드라이브', { exact: true }).first();
  const candidates = [
    page.getByRole('checkbox', { name: label }),
    page.getByRole('switch', { name: label }),
    page.getByLabel(label),
    page.locator('.ant-checkbox-wrapper').filter({ hasText: label }).locator('input[type="checkbox"]'),
    page.locator('div, .ant-form-item, .form-item, .ant-row, label').filter({ hasText: label })
      .locator('input[type="checkbox"], .ant-checkbox-input, button[role="switch"], .ant-switch')
      .first(),
  ];

  if (await isVisibleSoon(labelText, 1_500)) {
    const row = page.locator('div, label, .ant-form-item, .ant-row, .ant-checkbox-wrapper')
      .filter({ has: labelText })
      .last();
    candidates.unshift(row.locator('input[type="checkbox"], .ant-checkbox').first());
  }

  for (const locator of candidates) {
    const control = locator.first();
    if (!await isVisibleSoon(control, 800)) continue;
    const checked = await control.getAttribute('aria-checked') === 'true'
      || await control.isChecked().catch(() => false);
    if (!checked) await control.click({ force: true });
    return true;
  }

  if (await isVisibleSoon(labelText, 800)) {
    await labelText.click();
    return true;
  }
  return false;
}

export type OctaviaInstanceOptions = {
  name: string;
  imageName: string;
  flavorName: string;
  networkName: string;
  subnetName: string;
  securityGroupName: string;
  volumeTypeName: string;
  volumeSize?: string;
};

export async function createOctaviaBackendInstance(
  page: Page,
  options: OctaviaInstanceOptions,
  expectedProject?: string,
): Promise<string> {
  const listPath = await openInstanceList(page, expectedProject);
  await clickListCreate(page);
  await waitForCreateForm(page);

  let filledName = false;
  let filledImage = false;
  let filledFlavor = false;
  let filledNetwork = false;
  let filledSg = false;
  let filledVolumeType = false;
  let filledVolumeSize = false;
  let enabledConfigDrive = false;

  for (let step = 0; step < 8; step += 1) {
    const form = pageCreateSurface(page);
    if (!filledName) {
      filledName = await fillResourceName(form, options.name);
      if (!filledName) {
        throw new Error(`인스턴스 이름 입력란을 찾지 못했습니다: ${options.name}`);
      }
    }
    if (!filledImage) {
      filledImage = await selectImageByName(page, options.imageName);
    }
    if (!filledFlavor) {
      filledFlavor = await selectFlavorByName(page, options.flavorName);
    }
    if (!filledNetwork) {
      filledNetwork = await addInstanceNetwork(page, options.networkName, options.subnetName);
    }
    if (!filledSg) {
      filledSg = await addInstanceSecurityGroup(page, options.securityGroupName);
    }
    if (!filledVolumeType) {
      filledVolumeType = await selectIfPresent(
        form,
        /볼륨 타입|Volume Type|볼륨 유형/,
        options.volumeTypeName,
      );
    }
    if (!filledVolumeSize) {
      filledVolumeSize = await fillVolumeSize(page, options.volumeSize ?? '12');
    }
    if (!enabledConfigDrive) {
      enabledConfigDrive = await enableConfigDrive(page);
    }
    if (!await advanceWizardOrReadyToSubmit(page)) break;
  }

  if (!filledImage) {
    throw new Error(`메타데이터 이미지 "${options.imageName}"를 인스턴스 소스 목록에서 찾지 못했습니다.`);
  }
  if (!filledFlavor) {
    throw new Error(`사전조건 인스턴스 유형 "${options.flavorName}"를 목록에서 찾지 못했습니다.`);
  }
  if (!filledNetwork) {
    throw new Error(`사전조건 DHCP 세그먼트 "${options.networkName}"를 인스턴스에 추가하지 못했습니다.`);
  }
  if (!enabledConfigDrive) {
    enabledConfigDrive = await enableConfigDrive(page);
  }
  if (!enabledConfigDrive) {
    throw new Error('설정 드라이브 체크박스를 찾지 못했습니다.');
  }

  if (!await isVisibleSoon(submitButton(page), 2_000)) {
    throw new Error('인스턴스 생성 버튼을 찾지 못했습니다. 마법사 필수 단계가 끝나지 않았습니다.');
  }

  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/compute\/servers(?:\?|$)/.test(url),
    `Octavia 인스턴스 ${options.name} 생성`,
  );
  await openContrabassList(page, listPath, expectedProject);
  await findTableRow(page, options.name);
  return listPath;
}

export async function waitInstanceActive(
  page: Page,
  name: string,
  expectedProject?: string,
): Promise<void> {
  const listPath = await openInstanceList(page, expectedProject);
  await waitForTableStatus(page, listPath, name, /ACTIVE|활성/, 10 * 60_000);
}

async function resolveVncPage(page: Page): Promise<Page> {
  const deadline = Date.now() + 20_000;
  while (Date.now() < deadline) {
    for (const candidate of page.context().pages()) {
      const marker = candidate.locator(
        '#noVNC_container, canvas.noVNC_canvas, #noVNC_connect_button, canvas',
      ).first();
      const logo = candidate.getByText(/noVNC/i).first();
      if (await marker.isVisible().catch(() => false) || await logo.isVisible().catch(() => false)) {
        return candidate;
      }
    }
    await page.waitForTimeout(300);
  }
  return page;
}

async function clickNoVncConnectIfNeeded(page: Page): Promise<void> {
  const canvas = page.locator('#noVNC_container canvas, canvas.noVNC_canvas, canvas').first();
  if (await canvas.isVisible().catch(() => false)) return;

  const connect = page.locator('#noVNC_connect_button').first()
    .or(page.locator('div, span, a').filter({ hasText: /연결|Connect/ }).filter({ visible: true }).last());
  if (await isVisibleSoon(connect, 8_000)) {
    await connect.click({ force: true });
    return;
  }

  await page.evaluate(() => {
    const nodes = Array.from(document.querySelectorAll('div, span, a, button'));
    const button = nodes.find((el) => {
      const text = (el.textContent || '').replace(/\s+/g, ' ').trim();
      return (text === '연결' || text === 'Connect') && el.getBoundingClientRect().width > 20;
    }) as HTMLElement | undefined;
    button?.click();
  }).catch(() => undefined);
}

export type ConsoleMenuStep = {
  keys: string;
  enter?: boolean;
  waitMs?: number;
};

export const SCALE_CONSOLE_STEPS: ConsoleMenuStep[] = [
  { keys: '8', enter: true },
  { keys: '2', enter: true },
];

function requireGuestCredentials(): { username: string; password: string } {
  const username = TEST_ENV.guestUsername?.trim();
  const password = TEST_ENV.guestPassword;
  if (!username || !password) {
    throw new Error(
      '옥타비아 웹콘솔 접속 계정(root/cloud1234, support/env.ts 고정값)이 비어 있습니다.',
    );
  }
  return { username, password };
}

// main.sh 메뉴 화면 표시(support/console.ts guestConsoleNeedsShellRecovery와 같은 기준).
const OCTAVIA_MAIN_MENU = /select\s*:|golden image test scripts|press enter for menu/i;

async function connectNoVncAndLogin(
  page: Page,
  afterMain: ConsoleMenuStep[] = SCALE_CONSOLE_STEPS,
): Promise<Page> {
  const { username, password } = requireGuestCredentials();
  const vnc = await resolveVncPage(page);

  // noVNC 화면이 늦게 뜨면 "연결" 버튼이 나중에 나타난다. 화면이 보일 때까지 연결 버튼을 다시 확인한다.
  const canvas = vnc.locator('#noVNC_container canvas, canvas.noVNC_canvas, canvas').first();
  const connectDeadline = Date.now() + 90_000;
  while (!await canvas.isVisible().catch(() => false) && Date.now() < connectDeadline) {
    await clickNoVncConnectIfNeeded(vnc);
    await canvas.waitFor({ state: 'visible', timeout: 5_000 }).catch(() => undefined);
  }
  await expect(canvas, 'noVNC 화면').toBeVisible({ timeout: 5_000 });
  await canvas.click({ position: { x: 40, y: 40 } });
  await vnc.waitForTimeout(800);

  // 로그인·main.sh 메뉴 진입은 OCR로 화면을 확인한다. 메뉴 번호 입력은 기존처럼 정해진 순서대로 보낸다.
  await loginGuestConsole(vnc, username, password, { waitForPrompts: true, promptTimeoutMs: 120_000 });
  await vnc.keyboard.type('./main.sh', { delay: 80 });
  await vnc.keyboard.press('Enter');
  await waitForGuestConsoleText(vnc, OCTAVIA_MAIN_MENU, {
    timeoutMs: 30_000,
    message: 'main.sh 메뉴 화면을 확인하지 못했습니다.',
    evidenceLabel: 'octavia-main-menu-unconfirmed',
  });

  for (const step of afterMain) {
    await vnc.waitForTimeout(step.waitMs ?? 1_000);
    if (step.keys) await vnc.keyboard.type(step.keys, { delay: 80 });
    if (step.enter !== false) await vnc.keyboard.press('Enter');
  }

  await vnc.waitForTimeout(3_000);
  return vnc;
}

async function confirmOpenWebConsole(page: Page): Promise<Page> {
  const dialog = page.locator('.ant-modal:visible, [role="dialog"]').filter({
    hasText: /웹\s*콘솔을 여시겠습니까|웹 콘솔 접근/,
  }).last();
  await expect(dialog, '웹콘솔 알림').toBeVisible({ timeout: 15_000 });
  const ok = dialog.getByRole('button', { name: '확인', exact: true }).last();
  const popupPromise = page.waitForEvent('popup', { timeout: 20_000 }).catch(() => null);
  await ok.click();
  await expect(dialog).toBeHidden({ timeout: 10_000 }).catch(() => undefined);
  return (await popupPromise) ?? page;
}

export async function openOctaviaWebConsole(
  page: Page,
  instanceName: string,
  expectedProject?: string,
  afterMain: ConsoleMenuStep[] = SCALE_CONSOLE_STEPS,
): Promise<Page> {
  await openInstanceList(page, expectedProject);
  let row = await findTableRow(page, instanceName);

  const rowConsole = row.getByRole('button', { name: /웹\s*콘솔|콘솔|Console/ }).first()
    .or(row.locator('[title*="콘솔"], [aria-label*="콘솔"], [title*="Console"]').first());
  if (await isVisibleSoon(rowConsole, 1_500)) {
    await rowConsole.click();
    const consolePage = await confirmOpenWebConsole(page);
    return connectNoVncAndLogin(consolePage, afterMain);
  }

  // 행 작업(…) 메뉴의 "웹 콘솔". 작업 버튼이 늦게 그려져도 공용 openRowAction이 재시도한다.
  const openedByMenu = await openRowAction(page, row, /웹\s*콘솔|콘솔|Console/)
    .then(() => true, () => false);
  if (openedByMenu) {
    const consolePage = await confirmOpenWebConsole(page);
    return connectNoVncAndLogin(consolePage, afterMain);
  }
  await openInstanceList(page, expectedProject);
  row = await findTableRow(page, instanceName);

  const nameLink = row.locator('a').filter({ hasText: instanceName }).first();
  if (await isVisibleSoon(nameLink, 1_500)) {
    await nameLink.click();
  } else {
    await row.getByText(instanceName, { exact: true }).first().click();
  }
  await expect(page.getByText(instanceName).first()).toBeVisible({ timeout: 15_000 });

  const tab = page.getByRole('tab', { name: /웹\s*콘솔|콘솔|Console/ }).first();
  if (await isVisibleSoon(tab, 5_000)) {
    await tab.click();
  } else {
    const nav = page.getByRole('link', { name: /웹\s*콘솔|콘솔|Console/ }).first()
      .or(page.getByText(/웹\s*콘솔|콘솔 연결/).first());
    if (await isVisibleSoon(nav, 2_000)) await nav.click();
  }

  const connect = page.getByRole('button', { name: /콘솔 연결|웹\s*콘솔|연결|Connect|Console/ }).first();
  if (await isVisibleSoon(connect, 3_000)) {
    await connect.click();
  }
  const consolePage = await confirmOpenWebConsole(page);
  return connectNoVncAndLogin(consolePage, afterMain);
}

function firstPrivateOrPublicIpv4(text: string): string | undefined {
  const ips = text.match(/\b\d{1,3}(?:\.\d{1,3}){3}\b/g) ?? [];
  return ips.find((ip) => ip !== '0.0.0.0' && ip !== '127.0.0.1');
}

export async function readLoadBalancerVip(
  page: Page,
  lbName: string,
  expectedProject?: string,
): Promise<string> {
  await openLoadBalancerList(page, expectedProject);
  const row = await findTableRow(page, lbName);
  const rowVip = firstPrivateOrPublicIpv4(await row.innerText());
  if (rowVip) return rowVip;

  const nameLink = row.locator('a').filter({ hasText: lbName }).first();
  if (await isVisibleSoon(nameLink, 1_500)) await nameLink.click();
  else await row.getByText(lbName, { exact: true }).first().click();

  const vipItem = page.locator('.ant-descriptions-item, .ant-form-item, .ant-row, li, div').filter({
    hasText: /VIP|가상 IP|IP 주소|Floating/,
  }).first();
  if (await isVisibleSoon(vipItem, 5_000)) {
    const labeled = firstPrivateOrPublicIpv4(await vipItem.innerText());
    if (labeled) return labeled;
  }
  const pageVip = firstPrivateOrPublicIpv4(await page.locator('body').innerText());
  if (!pageVip) {
    throw new Error(`로드밸런서 "${lbName}" VIP IP를 찾지 못했습니다.`);
  }
  return pageVip;
}

export type DistLoadBalancerOptions = {
  name: string;
  networkName: string;
  subnetName: string;
  memberNames: string[];
  referenceInstanceName?: string;
};

async function clickRadioCard(root: Page | Locator, label: RegExp): Promise<void> {
  // Ant Design은 input과 label이 둘 다 잡혀 .or()하면 strict mode로 죽는다.
  const radio = root.locator('.ant-radio-wrapper').filter({ hasText: label }).first();
  await expect(radio).toBeVisible({ timeout: 10_000 });
  await radio.click();
}

const ROUND_ROBIN_LABEL = /ROUND[_\s-]*ROBIN|라운드\s*로빈|Round\s*Robin/i;

async function selectRoundRobinAlgorithm(page: Page): Promise<void> {
  const shown = page.locator('.ant-select-selector').filter({ hasText: /LEAST|ROUND|SOURCE/i }).first();
  await expect(shown, '풀 알고리즘 선택').toBeVisible({ timeout: 10_000 });
  await shown.click();

  const clicked = await page.evaluate(() => {
    const nodes = Array.from(document.querySelectorAll(
      '.ant-select-dropdown:not(.ant-select-dropdown-hidden) [role="option"]',
    )) as HTMLElement[];
    const visible = nodes.find((el) => {
      const label = (el.getAttribute('aria-label') || el.textContent || '').trim();
      if (label !== 'ROUND_ROBIN') return false;
      const box = el.getBoundingClientRect();
      return box.width > 0 && box.height > 0 && box.top >= 0 && box.bottom <= window.innerHeight + 8;
    });
    visible?.click();
    return Boolean(visible);
  });
  if (!clicked) {
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('Enter');
  }

  await expect(
    page.locator('.ant-select-selection-item').filter({ hasText: ROUND_ROBIN_LABEL }).first(),
    '풀 알고리즘이 ROUND_ROBIN이어야 합니다',
  ).toBeVisible({ timeout: 10_000 });
}

async function enableVisibleUsageOption(page: Page): Promise<boolean> {
  if (!await isVisibleSoon(page.getByText(/사용 여부/), 800)) return false;
  await clickRadioCard(page, /^사용$/);
  await page.waitForTimeout(800);
  return true;
}

const LB_CHILD_NAME_MAX = 30;

function octaviaChildName(lbName: string, suffix: 'l' | 'p' | 'h'): string {
  const name = `${lbName}-${suffix}`;
  return name.length <= LB_CHILD_NAME_MAX ? name : name.slice(0, LB_CHILD_NAME_MAX);
}

async function fillListenerAndPool(
  page: Page,
  lbName: string,
  algorithm?: 'ROUND_ROBIN',
): Promise<void> {
  const onListener = await isVisibleSoon(page.getByText('리스너 사용 여부', { exact: true }), 600);
  const onPool = await isVisibleSoon(page.getByText('풀 사용 여부', { exact: true }), 600);
  if (!onListener && !onPool) return;

  await enableVisibleUsageOption(page);

  const form = pageCreateSurface(page);
  if (onListener) {
    const named = await fillResourceName(form, octaviaChildName(lbName, 'l'));
    if (!named) throw new Error('리스너 이름을 입력하지 못했습니다.');
  } else {
    await fillResourceName(form, octaviaChildName(lbName, 'p'));
  }

  const http = page.locator('.ant-radio-wrapper').filter({ hasText: /^HTTP$/ }).first();
  if (await isVisibleSoon(http, 1_000)) {
    await http.click();
  }
  await selectIfPresent(form, /프로토콜|Protocol/, 'HTTP');
  await fillExactLabeledNumber(form, /^(프로토콜 포트|Protocol Port)\s*\*?$/, '80');
  if (onPool && algorithm === 'ROUND_ROBIN') {
    await selectRoundRobinAlgorithm(page);
  }
}

async function isPoolMemberStep(page: Page): Promise<boolean> {
  return isVisibleSoon(page.getByText('풀 멤버 사용 여부', { exact: true }), 1_000);
}

async function isPaginationInput(input: Locator): Promise<boolean> {
  return input.locator('xpath=ancestor::*[contains(@class,"ant-pagination")][1]')
    .count()
    .then(count => count > 0)
    .catch(() => false);
}

async function fillAddedMemberFields(page: Page, memberName: string): Promise<void> {
  const nameInputs = page.getByPlaceholder(/이름 입력/);
  await expect(nameInputs.first(), '풀 멤버 이름 입력').toBeVisible({ timeout: 10_000 });

  const count = await nameInputs.count();
  let index = count - 1;
  for (let i = 0; i < count; i += 1) {
    const value = await nameInputs.nth(i).inputValue().catch(() => '');
    if (!value) {
      index = i;
      break;
    }
  }

  const nameInput = nameInputs.nth(index);
  const portInput = page.getByPlaceholder(/포트 입력/).nth(index);
  const name = memberName.length <= LB_CHILD_NAME_MAX
    ? memberName
    : memberName.slice(0, LB_CHILD_NAME_MAX);

  await nameInput.click();
  await nameInput.fill(name);
  await expect(nameInput).toHaveValue(name);

  await portInput.click();
  await portInput.fill('80');
  await expect(portInput).toHaveValue('80');
}

async function expandInstanceRow(row: Locator): Promise<void> {
  const expand = row.locator(
    '.ant-table-row-expand-icon, [class*="expand-icon"], .anticon-right, .anticon-caret-right, .anticon-down',
  ).first();
  if (await isVisibleSoon(expand, 2_000)) {
    const cls = await expand.getAttribute('class') ?? '';
    if (!cls.includes('expanded') && !cls.includes('anticon-down')) {
      await expand.click();
    }
  } else {
    await row.locator('td').first().click();
  }
  await row.page().waitForTimeout(400);
}

async function memberNicRows(page: Page, memberName: string, segmentName?: string): Promise<Locator> {
  const following = page.getByText(memberName, { exact: true })
    .locator('xpath=ancestor::tr[1]/following-sibling::tr[position()<=6]');
  const scoped = following.locator('table tbody tr, tbody tr, tr').filter({
    hasText: /172\.\d+\.\d+\.\d+|(No name)/,
  });
  if (segmentName) {
    const matched = scoped.filter({ hasText: segmentName });
    if (await matched.count() > 0) return matched;
  }
  if (await scoped.count() > 0) return scoped;

  const global = page.locator('.ant-table tbody tr, table tbody tr').filter({
    hasText: /172\.\d+\.\d+\.\d+|(No name)/,
  });
  if (segmentName) {
    const matched = global.filter({ hasText: segmentName });
    if (await matched.count() > 0) return matched;
  }
  return global;
}

async function clickNicAdd(nicRow: Locator): Promise<boolean> {
  const addCell = nicRow.locator('td').last();
  const candidates = [
    addCell.getByText('+', { exact: true }),
    addCell.locator('.anticon-plus, [class*="plus"]'),
    addCell.locator('a, button, span'),
  ];
  for (const locator of candidates) {
    const target = locator.last();
    if (!await isVisibleSoon(target, 1_500)) continue;
    await target.click({ force: true });
    return true;
  }
  if (await isVisibleSoon(addCell, 800)) {
    await addCell.click({ force: true });
    return true;
  }
  return false;
}

async function confirmMemberPortDialog(page: Page): Promise<void> {
  const dialog = page.locator(
    '.ant-modal:visible, .ant-drawer:visible, .ant-popover:visible, .ant-popconfirm:visible',
  ).last();
  if (!await isVisibleSoon(dialog, 1_500)) return;

  const port = dialog.getByPlaceholder(/^포트 입력$/).first();
  if (await isVisibleSoon(port, 500)) {
    await port.fill('80');
  }
  const weight = formItemByExactLabel(dialog, /^(가중치|Weight)\s*\*?$/)
    .locator('.ant-input-number input, input[role="spinbutton"]')
    .first();
  if (await isVisibleSoon(weight, 500) && !await isPaginationInput(weight)) {
    await weight.fill('1');
  }

  const confirm = dialog.getByRole('button', { name: /확인|추가|저장|OK/ }).last();
  if (await isVisibleSoon(confirm, 800) && await confirm.isEnabled().catch(() => false)) {
    await confirm.click();
    await page.waitForTimeout(400);
  }
}

async function selectPoolMemberInstance(
  page: Page,
  memberName: string,
  segmentName?: string,
): Promise<void> {
  const row = page.locator('.ant-table-tbody > tr')
    .filter({ has: page.getByText(memberName, { exact: true }) })
    .first();
  await expect(row, `풀 멤버 인스턴스 "${memberName}"`).toBeVisible({ timeout: 15_000 });
  await expandInstanceRow(row);

  const nics = await memberNicRows(page, memberName, segmentName);
  const nicCount = await nics.count();
  if (nicCount === 0) {
    throw new Error(`풀 멤버 "${memberName}"의 포트(NIC) 행을 찾지 못했습니다.`);
  }

  let added = false;
  for (let i = 0; i < nicCount; i += 1) {
    const nicRow = nics.nth(i);
    if (!await nicRow.isVisible().catch(() => false)) continue;
    if (!await clickNicAdd(nicRow)) continue;
    await confirmMemberPortDialog(page);
    added = true;
    break;
  }

  if (!added) {
    throw new Error(`풀 멤버 "${memberName}" 추가(+)를 누르지 못했습니다.`);
  }

  await fillAddedMemberFields(page, memberName);
}

async function selectReferenceInstance(page: Page, instanceName: string): Promise<void> {
  const policy = page.getByText('기준 인스턴스 정책').first();
  if (!await isVisibleSoon(policy, 3_000)) return;

  const row = page.locator('.ant-table').filter({ hasText: '물리 위치' })
    .locator('tbody tr')
    .filter({ hasText: instanceName })
    .first();
  await expect(row, `기준 인스턴스 ${instanceName}`).toBeVisible({ timeout: 15_000 });
  await row.scrollIntoViewIfNeeded();
  await row.locator('.ant-radio-wrapper').first().click();
}

async function addPoolMembers(
  page: Page,
  memberNames: string[],
  segmentName?: string,
  referenceInstanceName?: string,
): Promise<boolean> {
  if (!await isPoolMemberStep(page)) return false;
  await enableVisibleUsageOption(page);

  for (const memberName of memberNames) {
    await selectPoolMemberInstance(page, memberName, segmentName);
  }

  await expect(page.getByText('이름을 입력해 주세요.')).toBeHidden({ timeout: 10_000 });
  await expect(page.getByText('포트를 입력해 주세요.')).toBeHidden({ timeout: 10_000 });
  const missing = page.getByText('풀 멤버를 하나 이상 추가해 주세요.');
  await expect(missing, '풀 멤버가 선택되지 않았습니다').toBeHidden({ timeout: 10_000 });
  return true;
}

async function selectLbVip(
  page: Page,
  networkName: string,
  subnetName: string,
): Promise<boolean> {
  const networkSelected = await selectTableRadioByName(
    page,
    /고정 IP 할당|할당 고정 IP|세그먼트/,
    networkName,
  );
  if (!networkSelected) {
    const form = pageCreateSurface(page);
    if (!await selectIfPresent(form, /^세그먼트$|^네트워크$|^VIP 세그먼트$|^VIP$/, networkName)) {
      return false;
    }
  }
  await selectTableRadioByName(page, /서브넷/, subnetName);
  await selectIfPresent(pageCreateSurface(page), /^서브넷$|^Subnet$|^VIP 서브넷$/, subnetName);
  return true;
}

async function fillHealthMonitor(page: Page, lbName: string): Promise<boolean> {
  if (!await isVisibleSoon(page.getByText(/헬스 체크 사용 여부/), 800)) {
    return false;
  }
  await clickRadioCard(page, /^사용$/);

  const form = pageCreateSurface(page);
  await fillResourceName(form, octaviaChildName(lbName, 'h'));
  const httpType = page.locator('.ant-radio-wrapper').filter({ hasText: /^HTTP$/ }).first();
  if (await isVisibleSoon(httpType, 3_000)) {
    await httpType.click();
  }
  await selectIfPresent(form, /유형|Type|프로토콜|Protocol/, /HTTP/);
  await fillLabeledInput(form, /지연|Delay/, '5');
  await fillLabeledInput(form, /타임아웃|Timeout/, '5');
  await fillLabeledInput(form, /최대 재시도|Max Retries|재시도/, '3');
  return true;
}

function isLoadBalancerCreateApi(url: string, method: string): boolean {
  return method === 'POST' && /load-balancer|loadbalancer|lbaas/i.test(url);
}

async function submitWizardForm(
  page: Page,
  matcher: (url: string, method: string) => boolean,
  label: string,
) {
  const responsePromise = page.waitForResponse(
    response => matcher(response.url(), response.request().method()),
    { timeout: 30_000 },
  );
  const save = page.getByRole('button', { name: '저장', exact: true }).last();
  const create = page.getByRole('button', { name: '생성', exact: true }).last();
  const button = await isVisibleSoon(save, 2_000) ? save : create;
  await expect(button, 'LB 저장/생성 버튼').toBeVisible({ timeout: 15_000 });
  await expect(button).toBeEnabled();
  await button.click();
  const response = await responsePromise;
  await assertContrabassResponse(response, label);
  return response;
}

export async function createRoundRobinLoadBalancer(
  page: Page,
  options: DistLoadBalancerOptions,
  expectedProject?: string,
): Promise<string> {
  const listPath = await openLoadBalancerList(page, expectedProject);
  await clickListCreate(page);
  await waitForCreateForm(page);

  let filledName = false;
  let filledVip = false;
  let filledMembers = false;

  for (let step = 0; step < 10; step += 1) {
    const form = pageCreateSurface(page);
    if (!filledName) filledName = await fillResourceName(form, options.name);
    if (!filledVip) filledVip = await selectLbVip(page, options.networkName, options.subnetName);
    await fillListenerAndPool(page, options.name, 'ROUND_ROBIN');
    if (!filledMembers) {
      filledMembers = await addPoolMembers(
        page,
        options.memberNames,
        options.networkName,
        options.referenceInstanceName ?? options.memberNames[0],
      );
    }
    await fillHealthMonitor(page, options.name);
    if (await isPoolMemberStep(page) && !filledMembers) {
      throw new Error('풀 멤버를 지정하지 못했습니다.');
    }
    if (filledMembers && await isPoolMemberStep(page)) {
      const next = page.getByRole('button', { name: /^(다음|Next)$/ }).last();
      if (await isVisibleSoon(next, 1_000)) {
        await expect(next, '풀 멤버 지정 후 다음').toBeEnabled({ timeout: 10_000 });
      }
    }
    if (!await advanceWizardOrReadyToSubmit(page)) break;
  }

  if (!filledMembers) {
    throw new Error(`풀 멤버(${options.memberNames.join(', ')})를 지정하지 못했습니다.`);
  }

  await submitWizardForm(
    page,
    isLoadBalancerCreateApi,
    `분산 로드밸런서 ${options.name} 생성`,
  );
  await openContrabassList(page, listPath, expectedProject);
  await findTableRow(page, options.name);
  return listPath;
}

export type ThresholdLoadBalancerOptions = DistLoadBalancerOptions & {
  scaleInCpu?: string;
  scaleOutCpu?: string;
  durationMinutes?: string;
  scaleInDuration?: string;
  scaleOutDuration?: string;
  scaleInCount?: string;
  scaleOutCount?: string;
  imageName?: string;
  flavorName?: string;
};

async function fillScalePolicy(page: Page, options: ThresholdLoadBalancerOptions): Promise<void> {
  const onThreshold = page.getByText('임계치 사용 여부', { exact: true }).first();
  if (!await isVisibleSoon(onThreshold, 800)) return;

  const useThreshold = onThreshold.locator(
    'xpath=following::label[contains(@class,"ant-radio-wrapper")][1]',
  );
  await expect(useThreshold, '임계치 사용').toBeVisible({ timeout: 10_000 });
  await useThreshold.click();
  await page.waitForTimeout(800);
  await selectReferenceInstance(page, options.referenceInstanceName ?? options.memberNames[0]);
  await page.waitForTimeout(500);
  await fillThresholdLaunchSource(page, options);

  const form = pageCreateSurface(page);
  const toggle = form.locator('.ant-form-item, .form-item, .ant-row').filter({
    hasText: /임계치|오토스케일|Scale/,
  }).getByRole('switch').first();
  if (await toggle.isVisible().catch(() => false)) {
    if (await toggle.getAttribute('aria-checked') !== 'true') {
      await toggle.click();
    }
  }
  await fillScalePolicyCard(page, /스케일\s*인\s*정책/, {
    duration: options.scaleInDuration ?? options.durationMinutes ?? '1',
    usage: options.scaleInCpu ?? '30',
    count: options.scaleInCount ?? '1',
  });
  await fillScalePolicyCard(page, /스케일\s*아웃\s*정책/, {
    duration: options.scaleOutDuration ?? options.durationMinutes ?? '1',
    usage: options.scaleOutCpu ?? '50',
    count: options.scaleOutCount ?? '3',
  });
}

/**
 * 스케일 인/아웃 정책 카드는 「유지 시간 → 사용률 → 최소(최대) 인스턴스 개수」
 * 순서로 숫자 입력이 세 개 있다. 정책 행 안쪽만 보고 순서대로 채운다.
 */
async function fillScalePolicyCard(
  page: Page,
  policyLabel: RegExp,
  values: { duration: string; usage: string; count: string },
): Promise<void> {
  const title = page.getByText(policyLabel).first();
  await expect(title, String(policyLabel)).toBeVisible({ timeout: 10_000 });
  await title.scrollIntoViewIfNeeded();

  // ant-form-item-label 같은 하위 래퍼가 아니라 폼 항목 자체까지 올라간다.
  const row = title.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " ")," ant-form-item ")'
    + ' or contains(concat(" ", normalize-space(@class), " ")," ant-row ")][1]',
  );

  const header = row.locator('.ant-collapse-header').first();
  if (await isVisibleSoon(header, 600) && await header.getAttribute('aria-expanded') === 'false') {
    await header.click();
    await page.waitForTimeout(400);
  }

  const spin = 'input[class*="ant-input-number-input"], .ant-input-number input, input[role="spinbutton"]';
  let inputs = row.locator(spin);
  await isVisibleSoon(inputs.first(), 3_000);
  if (await inputs.count() !== 3) {
    // 폼 구조가 달라도 정책 제목 다음에 오는 숫자 입력 세 개가 그 정책의 칸이다.
    inputs = title.locator(
      'xpath=following::input[contains(@class,"ant-input-number-input")'
      + ' or @role="spinbutton"][position()<=3]',
    );
  }
  await expect(inputs, `${policyLabel} 숫자 입력 3개`).toHaveCount(3, { timeout: 10_000 });

  await fillSpinValue(inputs.nth(0), values.duration);
  await fillSpinValue(inputs.nth(1), values.usage);
  await fillSpinValue(inputs.nth(2), values.count);

  await expect(inputs.nth(0), '유지 시간').toHaveValue(values.duration);
  await expect(inputs.nth(1), '사용률').toHaveValue(values.usage);
  await expect(inputs.nth(2), '인스턴스 개수').toHaveValue(values.count);
}

async function fillSpinValue(input: Locator, value: string): Promise<void> {
  await input.scrollIntoViewIfNeeded();
  await input.click();
  await input.press('Control+A');
  await input.fill(value);
  if (await input.inputValue() !== value) {
    await input.evaluate((el, next) => {
      const node = el as HTMLInputElement;
      node.value = next;
      node.dispatchEvent(new Event('input', { bubbles: true }));
      node.dispatchEvent(new Event('change', { bubbles: true }));
    }, value);
  }
}

async function clickInstanceSourceSetting(page: Page): Promise<boolean> {
  const sourceLabel = page.getByText('인스턴스 소스', { exact: true })
    .or(page.getByText(/^인스턴스 소스\s*\*$/))
    .first();
  await sourceLabel.scrollIntoViewIfNeeded().catch(() => undefined);
  if (!await isVisibleSoon(sourceLabel, 5_000)) return false;

  return page.evaluate(() => {
    const visible = (el: Element): boolean => {
      const style = window.getComputedStyle(el);
      const box = el.getBoundingClientRect();
      return style.display !== 'none'
        && style.visibility !== 'hidden'
        && box.width > 0
        && box.height > 0;
    };
    const directText = (el: Element): string => Array.from(el.childNodes)
      .filter((node) => node.nodeType === Node.TEXT_NODE)
      .map((node) => (node.textContent || '').replace(/\s+/g, ' ').trim())
      .join('')
      .trim();

    const source = Array.from(document.querySelectorAll('*')).find((el) => {
      if (!visible(el)) return false;
      const text = directText(el) || (el.childElementCount === 0 ? (el.textContent || '').trim() : '');
      return text === '인스턴스 소스' || /^인스턴스 소스\s*\*$/.test(text);
    }) as HTMLElement | undefined;
    if (!source) return false;

    const volumeMids = Array.from(document.querySelectorAll('*')).flatMap((el) => {
      if (!visible(el)) return [];
      const text = directText(el);
      if (text !== '볼륨' && text !== '볼륨 설정') return [];
      const box = el.getBoundingClientRect();
      return [box.y + box.height / 2];
    });

    const sourceBox = source.getBoundingClientRect();
    const sourceMid = sourceBox.y + sourceBox.height / 2;
    const candidates = Array.from(document.querySelectorAll('button, a, [role="button"], .ant-btn, span'))
      .filter((el) => visible(el) && (el.textContent || '').trim() === '설정')
      .map((el) => {
        const box = el.getBoundingClientRect();
        const mid = box.y + box.height / 2;
        return {
          el: el as HTMLElement,
          dy: Math.abs(mid - sourceMid),
          rightOfLabel: box.x >= sourceBox.x - 8,
          nearVolume: volumeMids.some((y) => Math.abs(y - mid) < 14),
        };
      })
      .filter((item) => item.rightOfLabel && !item.nearVolume && item.dy < 22)
      .sort((a, b) => a.dy - b.dy || a.el.getBoundingClientRect().x - b.el.getBoundingClientRect().x);

    const target = candidates[0]?.el;
    if (!target) return false;
    target.click();
    return true;
  });
}

async function sourceAlreadyHasImage(page: Page, imageName: string): Promise<boolean> {
  const placeholder = page.getByText('인스턴스 소스를 선택해 주세요').first();
  if (await isVisibleSoon(placeholder, 400)) return false;
  const body = await page.locator('body').innerText().catch(() => '');
  const sourceLine = body.split('\n').find((line) => line.includes('인스턴스 소스') && !line.includes('볼륨'));
  return Boolean(sourceLine && sourceLine.includes(imageName));
}

async function pickImageInOpenPicker(page: Page, imageName: string): Promise<boolean> {
  const picker = page.locator('.ant-modal:visible, .ant-drawer:visible').filter({
    hasText: /기존 인스턴스 설정|인스턴스 소스 타입/,
  }).last();
  if (!await isVisibleSoon(picker, 8_000)) return false;

  const imageType = picker.locator('.ant-radio-wrapper').filter({ hasText: /^이미지$/ }).first();
  if (await isVisibleSoon(imageType, 3_000)) {
    await imageType.click();
  }

  await searchDialogTable(picker, imageName);
  let picked = await selectRowRadio(picker, imageName);
  if (!picked) {
    const nextPage = picker.locator('.ant-pagination-item', { hasText: '2' }).first();
    if (await isVisibleSoon(nextPage, 800)) {
      await nextPage.click();
      await waitDialogTableReady(picker);
      picked = await selectRowRadio(picker, imageName);
    }
  }
  if (!picked) return false;

  const confirm = picker.getByRole('button', { name: /^확인$/ }).last();
  await expect(confirm, '인스턴스 소스 확인').toBeEnabled({ timeout: 10_000 });
  await confirm.click();
  await expect(picker).toBeHidden({ timeout: 10_000 });
  return true;
}

async function fillThresholdLaunchSource(
  page: Page,
  options: ThresholdLoadBalancerOptions,
): Promise<void> {
  if (!options.imageName) return;
  if (await sourceAlreadyHasImage(page, options.imageName)) return;

  if (!await clickInstanceSourceSetting(page)) {
    throw new Error(`인스턴스 소스 이미지 "${options.imageName}" 설정 버튼을 찾지 못했습니다.`);
  }
  const picked = await pickImageInOpenPicker(page, options.imageName);
  if (!picked) {
    throw new Error(`인스턴스 소스 이미지 "${options.imageName}"를 지정하지 못했습니다.`);
  }
}

export async function createThresholdLoadBalancer(
  page: Page,
  options: ThresholdLoadBalancerOptions,
  expectedProject?: string,
): Promise<string> {
  const listPath = await openLoadBalancerList(page, expectedProject);
  await clickListCreate(page);
  await waitForCreateForm(page);

  let filledName = false;
  let filledVip = false;
  let filledMembers = false;

  for (let step = 0; step < 10; step += 1) {
    const form = pageCreateSurface(page);
    if (!filledName) filledName = await fillResourceName(form, options.name);
    if (!filledVip) filledVip = await selectLbVip(page, options.networkName, options.subnetName);
    await fillListenerAndPool(page, options.name);
    if (!filledMembers) {
      filledMembers = await addPoolMembers(
        page,
        options.memberNames,
        options.networkName,
        options.referenceInstanceName ?? options.memberNames[0],
      );
    }
    await fillHealthMonitor(page, options.name);
    await fillScalePolicy(page, options);
    if (await isPoolMemberStep(page) && !filledMembers) {
      throw new Error('풀 멤버를 지정하지 못했습니다.');
    }
    if (filledMembers && await isPoolMemberStep(page)) {
      const next = page.getByRole('button', { name: /^(다음|Next)$/ }).last();
      if (await isVisibleSoon(next, 1_000)) {
        await expect(next, '풀 멤버 지정 후 다음').toBeEnabled({ timeout: 10_000 });
      }
    }
    if (!await advanceWizardOrReadyToSubmit(page)) break;
  }

  if (!filledMembers) {
    throw new Error(`풀 멤버(${options.memberNames.join(', ')})를 지정하지 못했습니다.`);
  }

  await submitWizardForm(
    page,
    isLoadBalancerCreateApi,
    `임계치 로드밸런서 ${options.name} 생성`,
  );
  await openContrabassList(page, listPath, expectedProject);
  await findTableRow(page, options.name);
  return listPath;
}

export async function waitLoadBalancerReady(
  page: Page,
  name: string,
  expectedProject?: string,
): Promise<void> {
  const listPath = await openLoadBalancerList(page, expectedProject);
  /*
   * 오퍼레이팅 상태(ONLINE)는 프로비저닝이 PENDING_CREATE/PENDING_UPDATE여도 먼저 ONLINE일 수 있다.
   * 그래서 프로비저닝 상태가 ACTIVE이고 행 어디에도 PENDING이 없을 때만 준비된 것으로 본다.
   */
  const provisioningActive = /^(?![\s\S]*PENDING)(?=[\s\S]*\bACTIVE\b)/i;
  await waitForTableStatus(page, listPath, name, provisioningActive, 10 * 60_000);
}
