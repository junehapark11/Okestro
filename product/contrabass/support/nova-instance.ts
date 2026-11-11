import { expect, type Locator, type Page } from '@playwright/test';
import { progress } from '../../../common/logging/contrabass-run-log';
import { assertContrabassResponse, waitForContrabassListReady } from '../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList, refreshContrabassMenuList } from '../ui/menu';
import { findTableRow, openRowAction, optionalRow } from '../ui/table';
import { confirmVisibleModal } from '../ui/form';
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
  const actionLabel = action.source.split('|', 1)[0];
  const isInstanceStart = isNovaServerStartPath(responsePath);
  if (isInstanceStart) {
    await waitForInstanceStatus(page, instanceName, /SHUTOFF|종료|꺼짐/i, 5 * 60_000);
  } else if (/reboot|리부트|마이그/i.test(action.source)) {
    await waitForInstancePowerMenuReady(page, instanceName);
  }

  await withContrabassAuthRetry(page, async () => {
    const row = await findInstanceRow(page, instanceName);
    await openRowAction(page, row, action, {
      maxAttempts: 3,
      actionLabel,
      refreshListOnRetry: true,
    });
    const responsePromise = page.waitForResponse(response => (
      ['POST', 'PUT'].includes(response.request().method())
      && responsePath.test(response.url())
      && response.status() !== 401
    ), { timeout: 45_000 });
    await confirmVisibleModal(page);
    await assertContrabassResponse(await responsePromise, `${instanceName} ${actionLabel}`);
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

/** 인스턴스 목록 행에서 헤더 이름을 기준으로 호스트 값을 읽는다. */
export async function readInstanceHost(page: Page, row: Locator): Promise<string> {
  await expect(row).toBeVisible({ timeout: 20_000 });
  const host = await readInstanceListColumn(page, row, /^호스트$|^Host$/i);
  if (host === '—') {
    throw new Error('인스턴스의 호스트 정보가 비어 있습니다.');
  }
  return host;
}

export async function readInstanceId(row: Locator, instanceName: string): Promise<string> {
  await expect(row.getByRole('link', { name: instanceName, exact: true })).toBeVisible();
  const id = await row.getAttribute('data-row-key');
  if (!id?.trim()) throw new Error(`${instanceName} 인스턴스 ID를 목록에서 찾지 못했습니다.`);
  return id.trim();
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

  const statusLabels: Readonly<Partial<Record<string, string>>> = {
    'ACTIVE|활성': 'ACTIVE(활성)',
    'SHUTOFF|종료|꺼짐': 'SHUTOFF(종료)',
  };
  const statusLabel = statusLabels[expected.source] ?? '목표 상태';
  progress(`인스턴스 ${statusLabel} 대기 (최대 ${Math.ceil(timeout / 60_000)}분)`, [
    `instance=${instanceName}`,
  ]);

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
