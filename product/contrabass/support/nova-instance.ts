import { expect, type Locator, type Page } from '@playwright/test';
import { progress } from '../../../common/log/contrabass-run-log';
import {
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  selectedImageName,
  TEST_ENV,
} from './env';
import {
  assertContrabassResponse,
  dismissVisibleCloudViewPanel,
  waitForContrabassListReady,
} from '../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList, refreshContrabassMenuList } from '../ui/menu';
import {
  findTableRow,
  selectTableRow,
  setTableRowChecked,
  openRowAction,
  optionalRow,
  applySearch,
} from '../ui/table';
import {
  selectDropdownOption,
  confirmVisibleModal,
  clickListCreate,
  waitForCreateSurface,
  clickCreateSubmitInSurface,
  submitCreateForm,
} from '../ui/form';
import { withContrabassAuthRetry } from './session-retry';

export async function openInstanceList(page: Page): Promise<void> {
  await openInstanceListByMenu(page);
}

/** 왼쪽 메뉴를 이용해 인스턴스 목록으로 이동한다. */
export async function openInstanceListByMenu(page: Page): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.instance);
}

export async function findInstanceRow(
  page: Page,
  instanceName: string,
): Promise<Locator> {
  await openInstanceListByMenu(page);
  return findTableRow(page, instanceName);
}

/** 인스턴스 상세로 진입한 뒤 표시 문구를 기준으로 탭을 연다. */
export async function openInstanceDetailTab(
  page: Page,
  instanceName: string,
  tabName: string | RegExp,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  const link = row.getByRole('link', { name: instanceName, exact: true }).first();
  await expect(link).toBeVisible({ timeout: 20_000 });
  await link.click();

  const roleTab = page.getByRole('tab', { name: tabName }).first();
  const textTab = page.getByText(tabName, { exact: true }).filter({ visible: true }).first();
  const tab = await roleTab.isVisible().catch(() => false) ? roleTab : textTab;
  await expect(tab).toBeVisible({ timeout: 30_000 });
  await tab.click();
  await waitForContrabassListReady(page).catch(() => undefined);
}

/** 리부트·시작 등 행 작업 메뉴를 열기 전 ACTIVE·RUNNING·작업 중이 아님을 확인한다. */
export async function waitForInstancePowerMenuReady(
  page: Page,
  instanceName: string,
  timeout = 3 * 60_000,
): Promise<void> {
  await waitForInstanceStatus(page, instanceName, /ACTIVE|활성/i, timeout);
  await expect.poll(async () => {
    const row = await optionalRow(page, instanceName);
    if (!row) return false;
    const text = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(text)) {
      throw new Error(`${instanceName} entered an error state: ${text}`);
    }
    if (/REBOOT|리부트|재시작|MIGRAT|마이그|BUILD|생성\s*중|SPAWN|RESIZE|사양\s*변경/i.test(text)) {
      return false;
    }
    return /RUNNING|실행|가동/i.test(text);
  }, {
    timeout,
    intervals: [2_000, 5_000, 10_000],
    message: `${instanceName}가 전원 작업 메뉴를 열 수 있는 ACTIVE·RUNNING 상태가 되지 않았습니다.`,
  }).toBe(true);
  await page.waitForTimeout(2_000);
}

/** SHUTOFF 상태에서 행 ⋮ 메뉴 두 번째 항목(스크린: "시작") */
export const INSTANCE_POWER_MENU_START = /^(시작|Start|전원\s*켜기)$/i;

function isNovaServerStartPath(responsePath: RegExp): boolean {
  const sample = [
    'https://example/compute/servers/abc/start',
    'https://example/compute/servers/abc/start?foo=1',
    'https://example/compute/servers/abc/action/start',
  ];
  return sample.some(url => responsePath.test(url));
}

/** 인스턴스 작업 메뉴의 전원 동작을 실행하고 목표 상태까지 기다린다. */
export async function performInstancePowerAction(
  page: Page,
  instanceName: string,
  action: RegExp,
  responsePath: RegExp,
  expectedStatus: RegExp,
): Promise<void> {
  const actionLabel = String(action);
  const isInstanceStart = isNovaServerStartPath(responsePath);
  if (isInstanceStart) {
    await waitForInstanceStatus(page, instanceName, /SHUTOFF|종료|꺼짐/i, 5 * 60_000);
  } else if (/reboot|리부트|마이그/i.test(actionLabel)) {
    await waitForInstancePowerMenuReady(page, instanceName);
  }

  await withContrabassAuthRetry(page, async () => {
    const row = await findInstanceRow(page, instanceName);
    await openRowAction(page, row, action, {
      maxAttempts: 3,
      refreshListOnRetry: true,
    });
    const responsePromise = page.waitForResponse(response => (
      ['POST', 'PUT'].includes(response.request().method())
      && responsePath.test(response.url())
      && response.status() !== 401
    ), { timeout: 45_000 });
    await confirmVisibleModal(page);
    await assertContrabassResponse(await responsePromise, `${instanceName} ${action}`);
  });
  const statusWaitMs = isInstanceStart ? 10 * 60_000 : 5 * 60_000;
  await waitForInstanceStatus(page, instanceName, expectedStatus, statusWaitMs);
  if (/reboot|리부트/i.test(actionLabel)) {
    await page.waitForTimeout(2_000);
  }
}

async function readInstanceListColumn(
  page: Page,
  row: Locator,
  headerPattern: RegExp,
): Promise<string> {
  const table = page.locator('table').filter({ has: row }).first();
  const headers = (await table.locator('thead th').allInnerTexts())
    .map(header => header.replace(/\s+/g, ' ').trim());
  const columnIndex = headers.findIndex(header => headerPattern.test(header));
  if (columnIndex < 0) return '—';
  const value = (await row.locator('td').nth(columnIndex).innerText())
    .replace(/\s+/g, ' ')
    .trim();
  if (!value || /^-+$/.test(value)) return '—';
  return value;
}

export type InstanceRowSnapshot = {
  status: string;
  task: string;
  host: string;
  fingerprint: string;
};

/**
 * 인스턴스 목록 행에서 상태·전원 상태·호스트만 읽어 진행 로그에 쓴다.
 * 상태 열 제목에는 도움말 아이콘 글자가 붙고, "작업" 열은 전원 상태가 아니라 행 작업(…) 버튼이다.
 */
export async function readInstanceRowSnapshot(
  page: Page,
  row: Locator,
): Promise<InstanceRowSnapshot> {
  const status = await readInstanceListColumn(page, row, /^상태(?![가-힣])|^Status(?![a-z])/i);
  const task = await readInstanceListColumn(page, row, /^전원\s*상태|^Power|^Task$/i);
  const host = await readInstanceListColumn(page, row, /^호스트$|^Host$/i);
  return {
    status,
    task,
    host,
    fingerprint: `${status}|${task}|${host}`,
  };
}

function logInstanceRowProgress(
  instanceName: string,
  snapshot: InstanceRowSnapshot,
  previousHost: string,
): void {
  console.log(` >> ${instanceName}`);
  console.log(`             └ status=${snapshot.status}`);
  if (snapshot.task !== '—') {
    console.log(`             └ task=${snapshot.task}`);
  }
  const hostNote = snapshot.host === '—'
    ? `(출발 ${previousHost}, 이동 중)`
    : snapshot.host === previousHost
      ? previousHost
      : `${previousHost} → ${snapshot.host}`;
  console.log(`             └ host=${hostNote}`);
}

/** 인스턴스 목록 행에서 헤더 이름을 기준으로 호스트 값을 읽는다. */
export async function readInstanceHost(page: Page, row: Locator): Promise<string> {
  await expect(row).toBeVisible({ timeout: 20_000 });
  const host = await readInstanceListColumn(page, row, /^호스트$|^Host$/i);
  if (host === '—') {
    throw new Error('인스턴스의 호스트 정보가 비어 있습니다.');
  }
  return host;
}

/**
 * 마이그레이션 후 ACTIVE/RUNNING 상태와 호스트 변경을 함께 기다린다.
 * 마이그레이션 중 행에 ERROR/실패 표시가 잠깐 보였다가 정상 완료되는 경우가 있어(다른 환경 047 실행),
 * 오류 표시는 로그만 남기고 계속 기다린다. 끝까지 바뀌지 않으면 마지막 행 내용을 붙여 실패한다.
 */
export async function waitForInstanceHostChange(
  page: Page,
  instanceName: string,
  previousHost: string,
  timeout = 10 * 60_000,
): Promise<{ host: string; row: Locator }> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  let changedHost = '';
  let lastFingerprint = '';
  let lastSnapshot: InstanceRowSnapshot = {
    status: '—',
    task: '—',
    host: '—',
    fingerprint: '',
  };
  let errorSeen = false;
  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, instanceName);
    if (!row) {
      lastSnapshot = {
        status: '—',
        task: '—',
        host: '—',
        fingerprint: 'missing',
      };
      if (lastFingerprint !== lastSnapshot.fingerprint) {
        console.log(` >> ${instanceName}`);
        console.log('             └ result=목록에서 행 없음');
        lastFingerprint = lastSnapshot.fingerprint;
      }
      return false;
    }
    const snapshot = await readInstanceRowSnapshot(page, row);
    if (snapshot.fingerprint !== lastFingerprint) {
      logInstanceRowProgress(instanceName, snapshot, previousHost);
      lastFingerprint = snapshot.fingerprint;
    }
    lastSnapshot = snapshot;
    const rowText = `${snapshot.status} ${snapshot.task} ${snapshot.host}`;
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      if (!errorSeen) console.log(` >> ${instanceName}에 오류 표시가 보입니다. 일시적일 수 있어 계속 기다립니다.`);
      errorSeen = true;
      return false;
    }
    const taskRunning = /RUNNING|실행|가동/i.test(snapshot.task)
      || /RUNNING|실행|가동/i.test(snapshot.status);
    if (!/ACTIVE|활성/i.test(snapshot.status) || !taskRunning) {
      return false;
    }
    const host = await readInstanceHost(page, row);
    if (host === previousHost) return false;
    changedHost = host;
    return true;
  }, {
    timeout,
    intervals: [30_000],
  }).toBe(true).catch(error => {
    const lastStatus = lastSnapshot.fingerprint === 'missing'
      ? '목록에서 행 없음'
      : `status=${lastSnapshot.status}, task=${lastSnapshot.task}, host=${lastSnapshot.host}`;
    throw new Error(
      `${instanceName}의 호스트가 ${previousHost}에서 바뀌지 않았거나 ACTIVE·RUNNING이 되지 않았습니다. 마지막: ${lastStatus}`,
      { cause: error },
    );
  });
  if (errorSeen) console.log(` >> ${instanceName}: 중간에 오류 표시가 있었지만 정상 완료되었습니다.`);

  return {
    host: changedHost,
    row: await findTableRow(page, instanceName),
  };
}

export async function waitForInstanceStatus(
  page: Page,
  instanceName: string,
  expected: RegExp,
  timeout = 10 * 60_000,
): Promise<string> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  console.log(`\n [NOVA] ${instanceName} 상태가 ${expected}가 될 때까지 대기합니다 (최대 ${Math.round(timeout / 60_000)}분)\n`);

  let rowText = '';
  await expect.poll(async () => {
    // 목록의 실시간 상태 갱신을 사용하며, 동일한 검색 조건은 다시 등록하지 않는다.
    const row = await optionalRow(page, instanceName);
    if (!row) return '';
    rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText) && !expected.test(rowText)) {
      throw new Error(`${instanceName} entered an error state: ${rowText}`);
    }
    return rowText;
  }, {
    timeout,
    intervals: [30_000],
    message: `${instanceName} 상태가 ${String(expected)}로 변경되지 않았습니다.`,
  }).toMatch(expected);
  return rowText;
}

type InstanceReadyState = { status: string; powerState: string };

export type WaitForInstancesReadyOptions = {
  searchText: string;
  timeoutMs?: number;
  intervalMs?: number;
};

/** 공통 검색 결과에서 지정한 인스턴스 모두의 ACTIVE/RUNNING을 확인한다. 상세·API는 사용하지 않는다. */
export async function waitForInstancesReady(
  page: Page,
  instanceNames: readonly string[],
  options: WaitForInstancesReadyOptions,
): Promise<void> {
  const names = [...new Set(instanceNames)];
  if (names.length === 0) return;
  if (!options.searchText.trim()) throw new Error('인스턴스 상태 확인 검색어가 비어 있습니다.');
  const timeout = options.timeoutMs ?? 10 * 60_000;
  const interval = options.intervalMs ?? 30_000;
  if (timeout <= 0 || interval <= 0) throw new Error('인스턴스 상태 확인 대기시간은 양수여야 합니다.');
  await openInstanceListByMenu(page);
  await applySearch(page, options.searchText);
  const deadline = Date.now() + timeout;
  let summary = '';
  let previousSummary = '';
  while (Date.now() < deadline) {
    const states = await readInstancesReadyStates(page, names, deadline);
    summary = names.map(name => {
      const state = states.get(name);
      return `${name}: ${state ? `${state.status} / ${state.powerState}` : '목록에 없음'}`;
    }).join('\n');
    const ready = names.filter(name => {
      const state = states.get(name);
      return state?.status.toUpperCase() === 'ACTIVE' && state.powerState.toUpperCase() === 'RUNNING';
    });
    if (summary !== previousSummary) {
      progress(`인스턴스 생성 확인: ${ready.length}/${names.length} 완료`, summary.split('\n'));
      previousSummary = summary;
    }
    const failed = names.filter(name => /^(ERROR|FAILED|오류|실패)$/i.test(states.get(name)?.status ?? ''));
    if (failed.length) throw new Error(`인스턴스 생성 실패: ${failed.join(', ')}\n${summary}`);
    if (ready.length === names.length) return;
    const remaining = deadline - Date.now();
    if (remaining <= 0) break;
    await page.waitForTimeout(Math.min(interval, remaining));
    if (Date.now() >= deadline) break;
    await refreshContrabassMenuList(page);
    // 메뉴 재진입으로 검색이 초기화된 경우만 재적용한다. 같은 태그는 applySearch가 유지한다.
    await applySearch(page, options.searchText);
  }
  throw new Error(`인스턴스 전체가 ${Math.round(timeout / 1000)}초 안에 ACTIVE / RUNNING이 되지 않았습니다.\n${summary}`);
}

/** 검색 결과의 페이지를 순회한다. 각 확인 주기에서 상태를 새로 수집한다. */
async function readInstancesReadyStates(
  page: Page,
  names: readonly string[],
  deadline: number,
): Promise<Map<string, InstanceReadyState>> {
  const firstButton = page.getByRole('button', { name: /^(첫 페이지|First Page|keyboard_double_arrow_left)$/i }).first();
  const firstAntPage = page.locator('.ant-pagination:visible .ant-pagination-item-1').first();
  if (await firstButton.isVisible() && await firstButton.isEnabled()) {
    await firstButton.click();
    await waitForContrabassListReady(page);
  } else if (await firstAntPage.isVisible() && !/ant-pagination-item-active/.test(await firstAntPage.getAttribute('class') ?? '')) {
    await firstAntPage.click();
    await waitForContrabassListReady(page);
  }

  const states = new Map<string, InstanceReadyState>();
  const targets = new Set(names);
  const wrapper = page.locator('.ant-table-wrapper:visible').filter({
    has: page.getByRole('columnheader', { name: /^(?:인스턴스|Instance(?: Name)?)(?:\s+swap_vert)?\s*$/i }),
  }).first();
  await expect(wrapper, '인스턴스 상태 확인 목록').toBeVisible();
  const headerCells = wrapper.getByRole('columnheader');
  const headers = await headerCells.allInnerTexts();
  const labels = headers.map(text => text.replace(/\s+/g, '').replace(/(?:help|swap_vert)$/i, ''));
  const nameIndex = labels.findIndex(label => /^(인스턴스|Instance|InstanceName)$/i.test(label));
  const statusIndex = labels.findIndex(label => /^(상태|Status)$/i.test(label));
  const powerIndex = labels.findIndex(label => /^(전원상태|PowerState|PowerStatus)$/i.test(label));
  if ([nameIndex, statusIndex, powerIndex].some(index => index < 0)) {
    throw new Error(`인스턴스명·상태·전원 상태 열을 찾지 못했습니다: ${headers.join(' | ')}`);
  }
  while (Date.now() < deadline) {
    const rows = wrapper.locator('tbody tr:visible');
    for (let index = 0; index < await rows.count(); index += 1) {
      const cells = await rows.nth(index).getByRole('cell').allInnerTexts();
      const name = cells[nameIndex]?.replace(/\s+/g, '');
      if (!name || !targets.has(name)) continue;
      states.set(name, {
        status: cells[statusIndex]?.trim() ?? '',
        powerState: cells[powerIndex]?.trim() ?? '',
      });
    }
    if (states.size === targets.size) break;
    const nextButton = page.getByRole('button', { name: /^(다음 페이지|Next Page|keyboard_arrow_right)$/i }).first();
    const nextAntPage = page.locator('.ant-pagination:visible .ant-pagination-next:not(.ant-pagination-disabled)').first();
    if (await nextButton.isVisible()) {
      if (!await nextButton.isEnabled()) break;
      await nextButton.click();
    } else if (await nextAntPage.isVisible()) {
      await nextAntPage.click();
    } else {
      break;
    }
    await waitForContrabassListReady(page);
  }
  return states;
}

/** 인스턴스 사양 변경 후 ACTIVE 상태와 대상 인스턴스 유형 반영을 함께 기다린다. */
export async function waitForInstanceFlavor(
  page: Page,
  instanceName: string,
  flavorName: string,
  timeout = 10 * 60_000,
): Promise<Locator> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, instanceName);
    if (!row) return false;
    const rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${instanceName} entered an error state: ${rowText}`);
    }
    return /ACTIVE|활성/i.test(rowText) && rowText.includes(flavorName);
  }, {
    timeout,
    intervals: [30_000],
    message: `${instanceName}의 인스턴스 유형이 ${flavorName}(으)로 변경되지 않았습니다.`,
  }).toBe(true);

  return findTableRow(page, instanceName);
}

type ContrabassIdsKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

export type NovaInstanceCreateOptions = {
  role: 'DHCP' | 'STATIC' | 'NONSTOP';
  name: string;
  description: string;
  idsKey: ContrabassIdsKey;
  flavorName: string;
  networkName: string;
  subnetName?: string;
  fixedIp?: string;
  enableSnapshotSchedule?: boolean;
  enableNonstop?: boolean;
  toggleKeypairName?: string;
  verifySecurityGuide?: boolean;
  instanceSnapshotName?: string;
  placementGroupName?: string;
  /** 호스트 지정 시 고를 컴퓨트 호스트. 없으면 기존처럼 "자동 지정"을 유지한다. */
  hostName?: string;
  /** hostName과 함께 고를 가용성 존. 기본값 nova. */
  availabilityZone?: string;
  /** 생성 폼에서 고를 프로젝트. 없으면 PROJECT_NAME. (INT-CON-046 쿼터 프로젝트) */
  projectName?: string;
  /** 고를 보안 그룹. 없으면 사전조건 보안 그룹(PW_SG_NAME). 'default'면 default만 체크한다. (INT-CON-046) */
  securityGroupName?: string;
  expectFailure?: boolean;
  skipIdsSave?: boolean;
  skipStatusWait?: boolean;
};

function novaFormItem(root: Page | Locator, label: string | RegExp): Locator {
  return root
    .locator('.form-item > .item-label')
    .filter({ hasText: label })
    .first()
    .locator('..');
}

function novaNumberInputByLabel(
  root: Page | Locator,
  label: string | RegExp,
): Locator {
  const formItem = novaFormItem(root, label);
  return formItem
    .getByRole('spinbutton')
    .or(formItem.locator('.ant-input-number-input'))
    .first();
}

async function nextNovaCreateStep(page: Page): Promise<void> {
  const button = page.getByRole('button', { name: '다음', exact: true });
  await expect(button).toBeVisible({ timeout: 15_000 });
  await expect(button).toBeEnabled();
  await button.click();
}

async function setNovaCheckboxByText(
  root: Page | Locator,
  label: string | RegExp,
  checked: boolean,
): Promise<void> {
  const roleCheckbox = root.getByRole('checkbox', { name: label }).first();
  const control = await roleCheckbox.count() > 0
    ? roleCheckbox
    : root.getByLabel(label).first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  if (checked) {
    await control.check();
    await expect(control).toBeChecked();
  } else {
    await control.uncheck();
    await expect(control).not.toBeChecked();
  }
}

async function setNovaSwitchByText(
  page: Page,
  label: string | RegExp,
  enabled: boolean,
): Promise<void> {
  const direct = page.getByRole('switch', { name: label }).first();
  const control = await direct.isVisible().catch(() => false)
    ? direct
    : novaFormItem(page, label).getByRole('switch').first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  const current = await control.getAttribute('aria-checked') === 'true';
  if (current !== enabled) await control.click();
}

export async function selectNovaNamedRow(
  root: Page | Locator,
  name: string,
  options?: {
    onRetry?: () => Promise<void>;
  },
): Promise<void> {
  const page = 'goto' in root ? root : root.page();
  let lastError: unknown;
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    try {
      const row = root.locator('tbody tr').filter({ hasText: name }).first();
      await selectTableRow(row);
      return;
    } catch (error) {
      lastError = error;
      if (attempt >= 2) break;
      if (options?.onRetry) {
        await options.onRetry();
      } else {
        await page.waitForTimeout(2_000);
      }
    }
  }
  throw lastError;
}

async function clickVisibleDropdownOption(
  dropdown: Locator,
  selector: Locator,
  option: string | RegExp,
): Promise<boolean> {
  const roleOption = dropdown.getByRole('option', { name: option }).first();
  if (await roleOption.isVisible().catch(() => false)) {
    await roleOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }

  const fallbackOption = dropdown
    .locator('.ant-select-item-option')
    .filter({ hasText: option })
    .first();
  if (await fallbackOption.isVisible().catch(() => false)) {
    await fallbackOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }
  return false;
}

/** 볼륨 타입 목록은 연 뒤 맨 위에서 한 줄씩 내려가며 찾는다. */
async function scanDropdownOption(
  selector: Locator,
  option: string | RegExp,
): Promise<void> {
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = selector.page();
  const dropdown = page.locator('.ant-select-dropdown:visible').last();
  await expect(dropdown).toBeVisible({ timeout: 10_000 });
  const holder = dropdown.locator('.rc-virtual-list-holder').first();

  if (await holder.isVisible().catch(() => false)) {
    await holder.evaluate((element: HTMLElement) => {
      element.scrollTop = 0;
      element.dispatchEvent(new Event('scroll'));
    });
    await page.waitForTimeout(400);
  }

  for (let attempt = 0; attempt < 80; attempt += 1) {
    if (await clickVisibleDropdownOption(dropdown, selector, option)) return;

    if (!(await holder.isVisible().catch(() => false))) {
      await page.keyboard.press('ArrowDown');
      await page.waitForTimeout(280);
      continue;
    }

    const reachedEnd = await holder.evaluate((element: HTMLElement) => {
      const maxScroll = Math.max(element.scrollHeight - element.clientHeight, 0);
      if (element.scrollTop >= maxScroll) return true;
      element.scrollTop = Math.min(element.scrollTop + 28, maxScroll);
      element.dispatchEvent(new Event('scroll'));
      return false;
    });
    await page.waitForTimeout(280);
    if (reachedEnd) break;
  }

  throw new Error(`드롭다운 옵션을 찾지 못했습니다: ${String(option)}`);
}

function selectedNovaVolumeTypeName(): string {
  const configuredName = TEST_ENV.volumeTypeName;
  if (!configuredName) return requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  return configuredName
    .replaceAll('*', '')
    .replaceAll('_', '')
    .trim()
    .toLowerCase() === 'default'
    ? 'default'
    : configuredName;
}

/** volumeTypeName을 주지 않으면 기존처럼 VOLUME_TYPE_NAME → preconditions 볼륨 타입 순으로 쓴다. */
export async function selectNovaVolumeType(
  page: Page,
  volumeTypeName: string = selectedNovaVolumeTypeName(),
): Promise<void> {
  const volumeType = novaFormItem(page, /볼륨 타입|볼륨 유형/);
  await expect(volumeType).toBeVisible({ timeout: 15_000 });
  const optionPattern = volumeTypeName === 'default'
    ? /^\s*(?:\*{0,2}default\*{0,2}|__DEFAULT__)\s*$/i
    : new RegExp(
      `^\\s*${volumeTypeName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`,
      'i',
    );
  const volumeTypeSelect = volumeType.locator('.ant-select').first();
  if (await volumeTypeSelect.isVisible().catch(() => false)) {
    await scanDropdownOption(volumeTypeSelect, optionPattern);
    return;
  }

  // 3.0.5 호환: 이전 화면은 볼륨 타입을 검색 가능한 테이블로 제공한다.
  const search = volumeType.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(search).toBeVisible({ timeout: 15_000 });
  await search.fill(volumeTypeName);
  await search.press('Enter');
  const typeRow = volumeType.locator('tbody tr').filter({ hasText: optionPattern }).first();
  await expect(typeRow).toBeVisible({ timeout: 20_000 });
  await selectTableRow(typeRow);
}

async function configureNovaImageAndFlavor(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const imageName = selectedImageName();
  const sourceSearch = page.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(sourceSearch).toBeVisible({ timeout: 15_000 });
  await sourceSearch.fill(imageName);
  await sourceSearch.press('Enter');
  await selectNovaNamedRow(page, imageName);

  const volumeSize = novaNumberInputByLabel(page, /볼륨 크기/);
  await expect(volumeSize).toBeVisible({ timeout: 15_000 });
  await volumeSize.fill('12');
  await volumeSize.press('Tab');
  await setNovaCheckboxByText(page, /인스턴스와 일괄 삭제/, true);
  await selectNovaVolumeType(page);

  const flavor = novaFormItem(page, /인스턴스 유형/);
  const flavorSearch = flavor.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(flavorSearch).toBeVisible({ timeout: 15_000 });
  await flavorSearch.fill(options.flavorName);
  await flavorSearch.press('Enter');
  await selectNovaNamedRow(flavor, options.flavorName);

  await setNovaSwitchByText(
    page,
    /무중단 인스턴스 유형 변경 허용/,
    Boolean(options.enableNonstop),
  );
  if (options.enableNonstop) {
    for (const label of [/최대 가상 CPU/, /최대 가상 메모리/]) {
      const input = novaNumberInputByLabel(page, label);
      await expect(input).toBeVisible({ timeout: 10_000 });
      await input.fill('16');
      await input.press('Tab');
      await expect(input).toHaveValue('16');
    }
  }
}

async function configureNovaSnapshotSourceAndFlavor(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const snapshotName = options.instanceSnapshotName;
  if (!snapshotName) {
    throw new Error('인스턴스 스냅샷 기반 생성에는 instanceSnapshotName이 필요합니다.');
  }

  const snapshotSource = page.getByRole('radio', { name: /인스턴스 스냅샷/ }).first();
  if (await snapshotSource.isVisible().catch(() => false)) {
    await expect(snapshotSource).toBeChecked();
  }
  await expect(page.getByText(snapshotName, { exact: false }).first())
    .toBeVisible({ timeout: 15_000 });

  await setNovaSwitchByText(page, /볼륨 생성/, true);
  const volumeSize = novaNumberInputByLabel(page, /볼륨 크기/);
  await expect(volumeSize).toBeVisible({ timeout: 15_000 });
  await volumeSize.fill('12');
  await volumeSize.press('Tab');
  await setNovaCheckboxByText(page, /인스턴스와 일괄 삭제/, true);

  await selectNovaVolumeType(page);

  const flavor = novaFormItem(page, /인스턴스 유형/);
  const flavorSearch = flavor.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(flavorSearch).toBeVisible({ timeout: 15_000 });
  await flavorSearch.fill(options.flavorName);
  await flavorSearch.press('Enter');
  await selectNovaNamedRow(flavor, options.flavorName);

  await setNovaSwitchByText(
    page,
    /무중단 인스턴스 유형 변경 허용/,
    Boolean(options.enableNonstop),
  );
}

async function dismissSegmentModalHints(modal: Locator): Promise<void> {
  for (const closeButton of await modal.getByRole('button', { name: 'close' }).all()) {
    if (await closeButton.isVisible().catch(() => false)) {
      await closeButton.click().catch(() => undefined);
    }
  }
}

async function searchNovaModalTable(
  modal: Locator,
  query: string,
): Promise<void> {
  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(search).toBeVisible({ timeout: 15_000 });
  await search.fill(query);
  await search.press('Enter');
  await waitForContrabassListReady(modal.page());
  await modal.page().waitForTimeout(800);
}

async function configureNovaNetwork(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  await dismissVisibleCloudViewPanel(page).catch(() => undefined);
  const addIp = page.getByRole('button', { name: /고정 IP 추가/ }).first();
  await expect(addIp).toBeVisible({ timeout: 15_000 });
  await addIp.click();
  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  await dismissSegmentModalHints(modal);

  if (!options.subnetName) {
    const automaticAllocation = modal.getByRole('radio', {
      name: /세그먼트 내 자동 할당/,
    }).first();
    await expect(automaticAllocation).toBeVisible({ timeout: 15_000 });
    await automaticAllocation.check();
    await expect(automaticAllocation).toBeChecked();
    await searchNovaModalTable(modal, options.networkName);
    await selectNovaNamedRow(modal, options.networkName, {
      onRetry: async () => {
        await dismissSegmentModalHints(modal);
        await searchNovaModalTable(modal, options.networkName);
      },
    });
    await modal.getByRole('button', { name: '추가', exact: true }).click();
    await expect(modal).toBeHidden({ timeout: 45_000 });
    return;
  }

  if (!options.fixedIp) {
    throw new Error('서브넷 내 수동 할당에는 fixedIp가 필요합니다.');
  }
  const manualAllocation = modal.getByRole('radio', {
    name: /서브넷 내 수동 할당/,
  }).first();
  await expect(manualAllocation).toBeVisible({ timeout: 15_000 });
  await manualAllocation.check();
  await expect(manualAllocation).toBeChecked();
  await searchNovaModalTable(modal, options.networkName);
  await selectNovaNamedRow(modal, options.networkName, {
    onRetry: async () => {
      await dismissSegmentModalHints(modal);
      await searchNovaModalTable(modal, options.networkName);
    },
  });
  await modal.getByRole('button', { name: '다음', exact: true }).click();
  await searchNovaModalTable(modal, options.subnetName);
  await selectNovaNamedRow(modal, options.subnetName, {
    onRetry: async () => {
      await searchNovaModalTable(modal, options.subnetName as string);
    },
  });
  await modal.getByRole('button', { name: '다음', exact: true }).click();

  const ip = modal.getByLabel(/IP|주소/).first()
    .or(modal.getByPlaceholder(/IP|주소/).first());
  await expect(ip).toBeVisible({ timeout: 15_000 });
  await ip.fill(options.fixedIp);
  await modal.getByRole('button', { name: '추가', exact: true }).click();
  await expect(modal).toBeHidden({ timeout: 45_000 });
}

async function configureNovaSecurity(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const securityGroupName = options.securityGroupName ?? requireIdsEnv(IDS_KEYS.SG_NAME);
  const useDefaultOnly = /^default$/i.test(securityGroupName);
  const securityGroup = novaFormItem(page, /보안 그룹/);
  const defaultRow = securityGroup.locator('tbody tr')
    .filter({ hasText: /^default/i })
    .first();
  if (!useDefaultOnly && await defaultRow.isVisible().catch(() => false)) {
    await setTableRowChecked(defaultRow, false);
  }

  const securityGroupSearch = securityGroup
    .getByPlaceholder(/항목 이름|Please enter|입력/)
    .first();
  await expect(securityGroupSearch).toBeVisible({ timeout: 15_000 });
  await securityGroupSearch.fill(securityGroupName);
  await securityGroupSearch.press('Enter');
  await setTableRowChecked(
    useDefaultOnly
      ? defaultRow
      : securityGroup.locator('tbody tr').filter({ hasText: securityGroupName }).first(),
    true,
  );

  if (options.verifySecurityGuide) {
    await expect(page.getByText(
      /인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
    ).first()).toBeVisible();
  }

  if (options.toggleKeypairName) {
    const keypair = novaFormItem(page, /키\s*페어|Key\s*Pair/i);
    await expect(keypair).toBeVisible({ timeout: 15_000 });
    const keypairSearch = keypair
      .getByPlaceholder(/항목 이름|Please enter|입력/)
      .first();
    await expect(keypairSearch).toBeVisible({ timeout: 15_000 });
    await keypairSearch.fill(options.toggleKeypairName);
    await keypairSearch.press('Enter');
    const keypairRow = keypair.locator('tbody tr')
      .filter({ hasText: options.toggleKeypairName })
      .first();
    await setTableRowChecked(keypairRow, true);
    await setTableRowChecked(keypairRow, false);
  }
}

async function configureNovaSnapshotSchedule(page: Page): Promise<void> {
  await setNovaSwitchByText(page, /스냅샷 자동 생성|백업 스케줄/, true);
  const target = new Date(Date.now() + 10 * 60_000);
  const timeItem = novaFormItem(page, /시간 선택/);
  const selectors = timeItem.locator('.ant-select');
  await expect(selectors).toHaveCount(2);
  await selectDropdownOption(selectors.nth(0), new RegExp(`^0?${target.getHours()}$`));
  await selectDropdownOption(
    selectors.nth(1),
    new RegExp(`^${String(target.getMinutes()).padStart(2, '0')}$`),
  );
  await selectDropdownOption(
    novaFormItem(page, /스냅샷 생성 횟수/).locator('.ant-select').first(),
    /^7(?:\s*회)?$/,
  );
}

/** Nova TC들이 공유하는 이미지·인스턴스 스냅샷 기반 인스턴스 생성 흐름. */
export async function createNovaInstance(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<Locator> {
  if (options.instanceSnapshotName) {
    await openContrabassMenuList(page, CONTRABASS_MENU.instanceSnapshot);
    const snapshotRow = await findTableRow(page, options.instanceSnapshotName);
    await expect(snapshotRow).toBeVisible();
    await openRowAction(page, snapshotRow, /인스턴스 생성|Create Instance/);
  } else {
    await openInstanceListByMenu(page);
    await clickListCreate(page);
  }
  const createSurface = await waitForCreateSurface(page, /인스턴스 생성|Create Instance/);

  const name = createSurface.getByPlaceholder(/이름을 입력해 주세요/).first();
  await expect(name).toBeVisible({ timeout: 15_000 });
  await name.fill(options.name);

  const description = createSurface.getByPlaceholder(/설명/).first();
  await expect(description).toBeVisible({ timeout: 15_000 });
  await description.fill(options.description);
  await expect(description).toHaveValue(options.description);
  if (!options.instanceSnapshotName) {
    await selectNovaNamedRow(page, options.projectName ?? TEST_ENV.projectName);
  }
  const normal = page.getByRole('radio', { name: /일반/ }).first();
  await expect(normal).toBeVisible({ timeout: 15_000 });
  await normal.check();
  await expect(normal).toBeChecked();
  if (options.placementGroupName) {
    const placement = page.getByRole('radio', { name: /배치 그룹/ }).first();
    await expect(placement).toBeVisible({ timeout: 15_000 });
    await placement.check();
    await expect(placement).toBeChecked();
    await selectNovaNamedRow(page, options.placementGroupName);
  } else {
    const host = page.getByRole('radio', { name: /호스트 지정/ }).first();
    await expect(host).toBeVisible({ timeout: 15_000 });
    await host.check();
    await expect(host).toBeChecked();
    if (options.hostName) {
      // 호스트 선택 상자는 가용성 존을 고른 뒤에야 [가용성 존, 호스트] 두 번째로 나타난다.
      const hostItem = novaFormItem(page, /^호스트 지정$/);
      const exact = (value: string) => new RegExp(`^${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`);
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostItem.locator('.ant-select').first(), exact(options.availabilityZone ?? 'nova'));
      const hostSelect = hostItem.locator('.ant-select').nth(1);
      await expect(hostSelect).toBeVisible({ timeout: 15_000 });
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostSelect, exact(options.hostName));
    }
  }
  await nextNovaCreateStep(page);

  if (options.instanceSnapshotName) {
    await configureNovaSnapshotSourceAndFlavor(page, options);
  } else {
    await configureNovaImageAndFlavor(page, options);
  }
  await nextNovaCreateStep(page);
  await configureNovaNetwork(page, options);
  await nextNovaCreateStep(page);
  await configureNovaSecurity(page, options);
  await nextNovaCreateStep(page);
  const autoPartition = novaFormItem(page, /디스크 파티셔닝/)
    .getByRole('radio', { name: /자동/ })
    .first();
  if (await autoPartition.isVisible().catch(() => false)) {
    await autoPartition.check();
    await expect(autoPartition).toBeChecked();
  }
  await setNovaCheckboxByText(page, /설정 디스크를 붙여서 인스턴스 부팅/, true);
  if (options.enableSnapshotSchedule) await configureNovaSnapshotSchedule(page);

  if (options.expectFailure) {
    await clickCreateSubmitInSurface(page.locator('body'));
    await expect(page.getByText(
      /실패|오류|호스트가 없|배치 정책|anti-?a[f]*inity|생성할 수 없|쿼터|quota/i,
    ).first()).toBeVisible({ timeout: 45_000 });
    return page.locator('body');
  }

  await submitCreateForm(
    page,
    page.locator('body'),
    (url, method) => method === 'POST' && /\/compute\/servers(?:\?|$)/.test(url),
    `${options.role} 인스턴스 생성`,
  );
  if (!options.skipIdsSave) saveIdsEnv(options.idsKey, options.name);
  if (options.skipStatusWait) {
    return page.locator('tbody tr').filter({ hasText: options.name }).first();
  }
  await waitForInstanceStatus(page, options.name, /ACTIVE|활성/i);
  return findTableRow(page, options.name);
}
