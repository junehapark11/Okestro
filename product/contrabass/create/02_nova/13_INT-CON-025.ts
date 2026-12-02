import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep, clickMenuItem } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { waitForContrabassReady } from '../../ui/screen';
import {
  findInstanceRow,
  openInstanceDetailTab,
  openInstanceListByMenu,
  performInstancePowerAction,
} from '../../support/nova-instance';
import {
  openPreparedGuestConsole,
  runGuestConsoleCommands,
} from '../../support/console';

/** 대시보드 화면·카드가 그려질 때까지 기다리는 상한 */
const DASHBOARD_READY_TIMEOUT_MS = 120_000;

/** 왼쪽 메뉴를 이용해 CONTRABASS 대시보드로 이동한다. */
async function openContrabassDashboardByMenu(page: Page): Promise<void> {
  const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
  if (pathname !== '/contrabass/dashboard') {
    await clickMenuItem(page, '대시보드');
  }
  await waitForContrabassReady(page);
  await expect(page).toHaveURL(/\/contrabass\/dashboard\/?$/);
}

/** ant-card-loading·ant-skeleton이 사라져 대시보드가 실제로 보일 때까지 기다린다. */
async function waitForDashboardCardsIdle(
  page: Page,
  timeoutMs = DASHBOARD_READY_TIMEOUT_MS,
): Promise<void> {
  await expect.poll(async () => (
    await page.locator('.ant-card-loading:visible').count()
    + await page.locator('.ant-skeleton:visible').count()
  ), {
    timeout: timeoutMs,
    intervals: [500, 1_000, 2_000],
    message: `대시보드 카드 로딩이 ${timeoutMs / 1000}초 안에 끝나지 않았습니다.`,
  }).toBe(0);
}

async function waitForContrabassDashboardSurface(page: Page): Promise<void> {
  await expect(page.getByText(/가상\s*자원\s*개요|Virtual\s*Resource/i).filter({ visible: true }).first())
    .toBeVisible({ timeout: DASHBOARD_READY_TIMEOUT_MS });
  await expect(page.getByText(/^프로젝트 가상 CPU 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: DASHBOARD_READY_TIMEOUT_MS });
  await expect(page.getByText(/^프로젝트 가상 Memory 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: DASHBOARD_READY_TIMEOUT_MS });
  await waitForDashboardCardsIdle(page);
  await waitForMetricCardsIdle(page, DASHBOARD_READY_TIMEOUT_MS);
}

/** 순위 표에 인스턴스 %가 채워질 때까지 기다린다(「-」·데이터 없음 구간 통과). */
async function waitForDashboardInstanceRankingReady(
  page: Page,
  instanceName: string,
): Promise<void> {
  await expect.poll(async () => {
    try {
      await readDashboardCpuRanking(page, instanceName);
      return true;
    } catch {
      return false;
    }
  }, {
    timeout: DASHBOARD_READY_TIMEOUT_MS,
    intervals: [2_000, 3_000, 5_000],
    message: `대시보드 순위 표에 ${instanceName} 지표가 ${DASHBOARD_READY_TIMEOUT_MS / 1000}초 안에 표시되지 않았습니다.`,
  }).toBe(true);
}

async function waitForMetricCardsIdle(page: Page, timeoutMs = 60_000): Promise<void> {
  await expect.poll(async () => page.locator('.ant-card-loading:visible').count(), {
    timeout: timeoutMs,
    intervals: [250, 500, 1_000],
    message: `지표 카드 로딩이 ${timeoutMs / 1000}초 안에 끝나지 않아 새로고침할 수 없습니다.`,
  }).toBe(0);
}

const REFRESH_DISABLED_MESSAGE = (seconds: number) =>
  `지표 새로고침 버튼이 ${seconds}초 동안 비활성 상태여서 누르지 못했습니다(지표 로딩이 끝나지 않음).`;
const REFRESH_NOT_REENABLED_MESSAGE =
  '지표 새로고침 후 버튼이 60초 안에 다시 활성화되지 않았습니다(지표 로딩이 끝나지 않음).';

async function clickMetricRefresh(page: Page, { waitAfterClick = true } = {}): Promise<void> {
  const semanticRefresh = page
    .getByRole('button', { name: /refresh.*기준|기준.*refresh|기준/i })
    .filter({ visible: true })
    .first();
  const textRefresh = page
    .locator('button')
    .filter({ hasText: /기준/ })
    .filter({ has: page.getByText('refresh', { exact: true }) })
    .filter({ visible: true })
    .first();
  const iconRefresh = page
    .locator('button')
    .filter({ has: page.locator('[aria-label="refresh"], .anticon-reload') })
    .filter({ visible: true })
    .first();
  let refresh = await semanticRefresh.isVisible().catch(() => false)
    ? semanticRefresh
    : textRefresh;
  if (!await refresh.isVisible().catch(() => false)) {
    refresh = iconRefresh;
  }

  await expect(refresh, '지표 새로고침 버튼이 30초 안에 표시되지 않았습니다.').toBeVisible({ timeout: 30_000 });
  await waitForMetricCardsIdle(page);
  await expect(refresh, REFRESH_DISABLED_MESSAGE(60)).toBeEnabled({ timeout: 60_000 });
  await refresh.scrollIntoViewIfNeeded().catch((error: unknown) => {
    throw new Error('지표 새로고침 버튼으로 화면을 이동하지 못했습니다.', { cause: error });
  });

  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      await refresh.click({ timeout: 15_000, force: attempt > 1 });
      break;
    } catch (error) {
      if (attempt >= 3) {
        throw new Error('지표 새로고침 버튼을 3번 눌렀지만 클릭되지 않았습니다.', { cause: error });
      }
      await page.waitForTimeout(1_000);
      await waitForMetricCardsIdle(page, 30_000).catch(() => undefined);
      await expect(refresh, REFRESH_DISABLED_MESSAGE(30)).toBeEnabled({ timeout: 30_000 });
    }
  }

  if (!waitAfterClick) return;
  await expect(refresh, REFRESH_NOT_REENABLED_MESSAGE).toBeEnabled({ timeout: 60_000 });
  await waitForMetricCardsIdle(page);
}

/** 인스턴스 모니터링 화면의 기준 시각 옆 새로고침 버튼을 실제 클릭한다. */
async function refreshInstanceMonitoring(page: Page): Promise<void> {
  await clickMetricRefresh(page);
}

/** 대시보드의 기준 시각 옆 새로고침 버튼을 실제 클릭한다. */
async function refreshContrabassDashboard(page: Page): Promise<void> {
  await clickMetricRefresh(page);
}

const METRIC_WAIT_OVERLAY_ID = 'contrabass-int-con-025-metric-wait';
/** 모니터링·대시보드 지표 poll 최대 대기 (5분) */
const METRIC_POLL_MAX_MS = 5 * 60_000;
const METRIC_UI_MAX_MS = 60_000;
const DASHBOARD_CPU_RISE_PERCENT_POINTS = 10;
const DASHBOARD_CPU_RANKING_TITLE = /^프로젝트 가상 CPU 할당량$/;

async function showMetricWaitOverlay(page: Page, message: string): Promise<() => Promise<void>> {
  await page.evaluate(({ id, text }) => {
    document.getElementById(id)?.remove();
    if (!document.body) return;

    const overlay = document.createElement('div');
    overlay.id = id;
    overlay.setAttribute('role', 'status');
    Object.assign(overlay.style, {
      position: 'fixed',
      inset: '0',
      zIndex: '2147483647',
      display: 'flex',
      alignItems: 'flex-start',
      justifyContent: 'center',
      paddingTop: '24px',
      background: 'rgba(15, 23, 42, 0.12)',
      cursor: 'wait',
      pointerEvents: 'none',
    });

    const notice = document.createElement('div');
    notice.textContent = text;
    Object.assign(notice.style, {
      padding: '12px 20px',
      borderRadius: '8px',
      background: '#111827',
      color: '#ffffff',
      fontSize: '14px',
      fontWeight: '600',
      boxShadow: '0 4px 16px rgba(0, 0, 0, 0.25)',
    });
    overlay.append(notice);
    document.body.append(overlay);
  }, { id: METRIC_WAIT_OVERLAY_ID, text: message });

  return async () => {
    await page.evaluate(id => document.getElementById(id)?.remove(), METRIC_WAIT_OVERLAY_ID)
      .catch(() => undefined);
  };
}

/** 모니터링 CPU 카드에 「데이터가 없습니다」만 표시될 때. */
class MonitoringNoDataError extends Error {
  constructor() {
    super('CPU 모니터링 카드에 수집된 지표가 없습니다(「데이터가 없습니다」).');
  }
}

async function readCurrentCpuUsage(page: Page): Promise<number> {
  const label = page
    .getByText(/^현재 가상 CPU 사용률$|^Current Virtual CPU Usage$/i)
    .filter({ visible: true })
    .first();
  try {
    await expect(label).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  } catch {
    const monitoringTab = page.getByRole('tab', { name: /모니터링|Monitoring/i }).first();
    const onMonitoring = await monitoringTab.getAttribute('aria-selected').catch(() => null);
    throw new Error(
      onMonitoring === 'true'
        ? '모니터링 탭은 열려 있으나 「현재 가상 CPU 사용률」 영역이 1분 안에 나타나지 않았습니다. UI/버전 차이 또는 탭 로딩 실패를 확인하세요.'
        : '인스턴스 모니터링 탭 또는 CPU 사용률 영역이 1분 안에 보이지 않았습니다.',
    );
  }
  const card = label.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-card ")][1]',
  );
  await expect(card).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  try {
    await expect(card).not.toHaveClass(/ant-card-loading/, { timeout: METRIC_UI_MAX_MS });
  } catch {
    throw new Error(
      'CPU 모니터링 카드 로딩이 1분 안에 끝나지 않았습니다.',
    );
  }

  let usage: number | undefined;
  await expect.poll(async () => {
    const text = (await card.innerText()).replace(/\s+/g, ' ').trim();
    // 로딩이 끝난 뒤 언제든 「데이터가 없습니다」가 보이면 바로 알린다(기준값은 새로고침 1회 후 30초까지 다시 보고 FAIL 판정).
    if (/데이터가 없습니다|no data/i.test(text) && !/(\d+(?:\.\d+)?)\s*%/.test(text)) {
      throw new MonitoringNoDataError();
    }
    const match = text.match(/(\d+(?:\.\d+)?)\s*%/);
    usage = match ? Number.parseFloat(match[1]) : undefined;
    return usage !== undefined;
  }, {
    timeout: METRIC_POLL_MAX_MS,
    intervals: [2_000, 3_000, 5_000],
    message: '5분 안에 현재 가상 CPU 사용률(%)을 읽지 못했습니다.',
  }).toBe(true);
  return usage as number;
}

/** 「가상 CPU 사용률」 그래프 카드(헤더 제목 정확 일치). 「현재 가상 CPU 사용률」 카드와 구분한다. */
function cpuUsageChartCard(page: Page): Locator {
  return page
    .locator('.ant-card')
    .filter({ has: page.locator('.ant-card-head-title').getByText(/^가상 CPU 사용률$|^Virtual CPU Usage$/i) })
    .filter({ visible: true })
    .first();
}

/** 지표 카드 상태: 로딩 중 / 빈 상태(「데이터가 없습니다」) / 데이터 있음. */
type MetricState = 'loading' | 'empty' | 'data';

/** 「가상 CPU 사용률」 그래프 카드 상태. 그래프(본문의 큰 canvas/svg)가 그려져야 데이터 있음으로 본다. */
async function cpuUsageChartState(page: Page, timeout: number): Promise<MetricState> {
  const card = cpuUsageChartCard(page);
  await expect(card, '모니터링 탭에 「가상 CPU 사용률」 그래프가 나타나지 않았습니다.').toBeVisible({ timeout });
  if (await card.evaluate(element => element.classList.contains('ant-card-loading'), undefined, { timeout })) return 'loading';
  if (await card.locator('.ant-skeleton, .ant-spin-spinning').filter({ visible: true }).count() > 0) return 'loading';
  const emptyTitles = card.locator('.ant-empty-title').filter({ hasText: /데이터가 없습니다|no data/i });
  if (await emptyTitles.filter({ visible: true }).count() > 0) return 'empty';
  const hasGraph = await card.evaluate(element => Array.from(element.querySelectorAll('.ant-card-body canvas, .ant-card-body svg'))
    .some(graph => graph.getBoundingClientRect().width > 100 && graph.getBoundingClientRect().height > 50), undefined, { timeout });
  return hasGraph ? 'data' : 'loading';
}

/** 로딩이 끝날 때까지(빈 상태 또는 데이터) 기다린다. 기한까지 로딩이면 실패. */
async function waitForMetricState(
  page: Page,
  readState: (timeout: number) => Promise<MetricState>,
  deadline: number,
  label: string,
): Promise<'empty' | 'data'> {
  for (;;) {
    const remaining = deadline - Date.now();
    const state = await readState(Math.max(1_000, remaining));
    if (state !== 'loading') return state;
    if (remaining <= 0) throw new Error(`${label} 로딩이 끝나지 않았습니다.`);
    await page.waitForTimeout(Math.min(1_000, remaining));
  }
}

/** 새로고침 뒤 재조회가 늦게 끝나도 이전 빈 상태를 확정하지 않도록, 데이터가 채워지기를 잠시 기다린다. */
const NO_DATA_RECHECK_MS = 30_000;

/**
 * 빈 상태(「데이터가 없습니다」)면 지표 새로고침 1회 후, 클릭 시점부터 30초까지 다시 보고 그래도 비어 있으면 true.
 * 처음부터 데이터가 있으면 새로고침하지 않고 false. 로딩 중은 데이터 있음으로 보지 않는다.
 */
async function stillNoDataAfterRefresh(
  page: Page,
  readState: (timeout: number) => Promise<MetricState>,
  label: string,
): Promise<boolean> {
  if (await waitForMetricState(page, readState, Date.now() + METRIC_UI_MAX_MS, label) === 'data') return false;
  // 30초는 실제 클릭 직후부터 센다. 클릭 뒤 버튼 재활성화·카드 로딩 대기도 이 30초 안에서 상태 확인으로 처리한다.
  await clickMetricRefresh(page, { waitAfterClick: false });
  const deadline = Date.now() + NO_DATA_RECHECK_MS;
  let lastState: MetricState | undefined;
  for (;;) {
    // 기한까지(기한 시각 포함) 시작한 조회만 판정에 쓴다. 기한 직전에 쉬었다면 기한 시각에 한 번 더 읽는다.
    const startedAt = Date.now();
    if (startedAt > deadline) break;
    lastState = await readState(Math.max(1_000, deadline - startedAt));
    if (lastState === 'data') return false;
    if (Date.now() >= deadline) break;
    await page.waitForTimeout(Math.min(3_000, deadline - Date.now()));
  }
  if (lastState === 'empty') return true;
  throw new Error(`${label} 로딩이 새로고침 후 ${NO_DATA_RECHECK_MS / 1000}초 안에 끝나지 않았습니다.`);
}

/**
 * 부하 전 모니터링 기준값을 읽는다. 「현재 가상 CPU 사용률」은 지표가 없어도 0%로 보이므로,
 * 「가상 CPU 사용률」 그래프가 새로고침 1회 후 30초까지 「데이터가 없습니다」면 FAIL 사유로 던진다.
 */
async function readBaselineCpuUsage(page: Page): Promise<number> {
  if (await stillNoDataAfterRefresh(page, timeout => cpuUsageChartState(page, timeout), '「가상 CPU 사용률」 그래프')) {
    throw new Error(
      '인스턴스 모니터링 「가상 CPU 사용률」에 새로고침 후에도 데이터가 없습니다(Prometheus 지표 수집 확인 필요).',
    );
  }
  return readCurrentCpuUsage(page);
}

/** 마지막으로 읽은 값을 실패 문장에 붙인다. */
function lastValueText(value: number | undefined): string {
  return value === undefined ? '값을 읽지 못함' : `마지막 값 ${value}%`;
}

async function waitForCpuUsage(
  page: Page,
  waitMessage: string,
  failureMessage: string,
  predicate: (usage: number) => boolean,
  timeout = METRIC_POLL_MAX_MS,
): Promise<number> {
  const removeOverlay = await showMetricWaitOverlay(page, waitMessage);
  let usage: number | undefined;
  let readError: unknown;
  try {
    await expect.poll(async () => {
      readError = undefined;
      try {
        await refreshInstanceMonitoring(page);
        usage = await readCurrentCpuUsage(page);
      } catch (error) {
        readError = error;
        throw error;
      }
      return predicate(usage);
    }, {
      timeout,
      intervals: [5_000],
    }).toBe(true);
  } catch (error) {
    // 새로고침·조회 자체가 실패했으면 그 사유를 그대로 남기고, 목표 미달일 때만 시간·마지막 값 문구를 쓴다.
    if (readError !== undefined) throw readError;
    throw new Error(`${failureMessage}(${lastValueText(usage)}).`, { cause: error });
  } finally {
    await removeOverlay();
  }
  return usage as number;
}

async function visibleMetricSurface(page: Page): Promise<Locator> {
  const cpuText = page.getByText(/가상\s*CPU|CPU\s*(?:사용|현황|Usage)/i).filter({ visible: true });
  await expect(cpuText.first()).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  return cpuText.first();
}

async function verifyDashboard(page: Page, instanceName: string): Promise<void> {
  await openContrabassDashboardByMenu(page);
  await waitForContrabassDashboardSurface(page);
  await waitForDashboardInstanceRankingReady(page, instanceName);
}

function rankingTitle(title: RegExp): string {
  return title.source.replace(/^\^|\$$/g, '');
}

/**
 * 대시보드 「프로젝트 가상 CPU 할당량」 카드의 Top 10 표 상태.
 * 표 placeholder(「데이터가 없습니다」, 아이콘 글자 포함)면 빈 상태, VM 행이 있으면 데이터 있음.
 * 다른 VM은 있는데 내 VM만 Top 10 밖인 경우는 데이터 있음이다(부하 전 0%로 보고 진행).
 */
async function dashboardCpuRankingState(page: Page, timeout: number): Promise<MetricState> {
  const heading = page.getByText(DASHBOARD_CPU_RANKING_TITLE).filter({ visible: true }).first();
  await expect(heading, `대시보드 「${rankingTitle(DASHBOARD_CPU_RANKING_TITLE)}」 카드가 나타나지 않았습니다.`)
    .toBeVisible({ timeout });
  const panel = heading.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-col ")][1]',
  );
  if (await panel.locator('.ant-card-loading, .ant-skeleton, .ant-spin-spinning').filter({ visible: true }).count() > 0) {
    return 'loading';
  }
  const placeholder = panel.locator('.ant-table-placeholder').filter({ hasText: /데이터가 없습니다/ });
  if (await placeholder.filter({ visible: true }).count() > 0) return 'empty';
  if (await panel.locator('tbody tr:not(.ant-table-placeholder)').filter({ visible: true }).count() > 0) return 'data';
  return 'loading';
}

async function readDashboardRankingUsage(
  page: Page,
  instanceName: string,
  title: RegExp,
): Promise<number> {
  const heading = page.getByText(title).filter({ visible: true }).first();
  await expect(heading).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  const panel = heading.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-col ")][1]',
  );
  const row = panel.locator('tbody tr').filter({ hasText: instanceName }).first();
  const rowVisible = await row.isVisible().catch(() => false);
  if (!rowVisible) {
    // 순위 표는 사용량 Top 10만 보여 준다. 다른 VM이 많으면 부하 전 우리 VM은 목록에 없을 수 있으므로
    // 0%로 보고 넘어가고, 부하 후 목록에 올라와 값이 오르는지로 판정한다.
    console.log(` >> 대시보드 ${String(title)} Top 10에 ${instanceName}이 없어 0%로 봅니다.`);
    return 0;
  }
  await expect(row).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  const rowText = (await row.innerText()).replace(/\s+/g, ' ').trim();
  if (/데이터가 없습니다|no data/i.test(rowText)) {
    throw new Error(
      `대시보드 「${rankingTitle(title)}」 순위에 ${instanceName}은 있으나 수집 데이터가 없습니다(「데이터가 없습니다」).`,
    );
  }
  const match = rowText.match(/(\d+(?:\.\d+)?)\s*%/);
  if (!match) {
    throw new Error(
      `대시보드 「${rankingTitle(title)}」 순위에서 ${instanceName}의 % 값을 읽지 못했습니다(행 내용: ${rowText}).`,
    );
  }
  return Number.parseFloat(match[1]);
}

async function readDashboardCpuRanking(page: Page, instanceName: string): Promise<number> {
  return readDashboardRankingUsage(page, instanceName, DASHBOARD_CPU_RANKING_TITLE);
}

async function waitForDashboardCpuRanking(
  page: Page,
  instanceName: string,
  waitMessage: string,
  failureMessage: string,
  predicate: (cpu: number) => boolean,
): Promise<number> {
  const removeOverlay = await showMetricWaitOverlay(
    page,
    waitMessage,
  );
  let cpu: number | undefined;
  let readError: unknown;
  try {
    await expect.poll(async () => {
      readError = undefined;
      try {
        await refreshContrabassDashboard(page);
        cpu = await readDashboardCpuRanking(page, instanceName);
      } catch (error) {
        readError = error;
        throw error;
      }
      return predicate(cpu);
    }, {
      timeout: METRIC_POLL_MAX_MS,
      intervals: [5_000],
    }).toBe(true);
  } catch (error) {
    // 새로고침·조회 자체가 실패했으면 그 사유를 그대로 남기고, 목표 미달일 때만 시간·마지막 값 문구를 쓴다.
    if (readError !== undefined) throw readError;
    throw new Error(`${failureMessage}(${lastValueText(cpu)}).`, { cause: error });
  } finally {
    await removeOverlay();
  }
  return cpu as number;
}

async function verifyInstanceMonitoring(page: Page, instanceName: string): Promise<void> {
  await openInstanceDetailTab(page, instanceName, /모니터링(?:\s*정보)?|Monitoring/i);
  await visibleMetricSurface(page);
}

/**
 * 025·026이 함께 쓰는 부하 상태. 부하는 한 번만 건다(025가 걸었으면 026이 이어받고, 아니면 026이 직접 건다).
 * 판정은 TC별로 따로 한다: 025는 대시보드, 026은 인스턴스 모니터링 탭.
 */
export type DashboardLoadSession = {
  instanceName: string;
  consolePage?: Page;
  /**
   * 부하 명령 입력을 시작했다. 정리 리부트와 026 이어받기 기준이다.
   * 입력 중 실패해도 VM에서 부하가 돌 수 있으므로, 026은 다시 걸지 않고 이어받는다(이중 부하 방지).
   */
  loadStarted: boolean;
  rebooted: boolean;
  baselineMonitoringCpu?: number;
  /** 025 1단계에서 모니터링 기준값을 읽다 난 오류. 025 판정에는 쓰지 않고 026 1단계에서 FAIL 사유로 쓴다. */
  monitoringBaselineError?: unknown;
  baselineDashboardCpu?: number;
  loadedDashboardCpu?: number;
};

export function createDashboardLoadSession(): DashboardLoadSession {
  return {
    instanceName: requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME),
    loadStarted: false,
    rebooted: false,
  };
}

const SOFT_REBOOT_ACTION = /소프트 리부트|Soft Reboot/i;
const SOFT_REBOOT_PATH = /\/compute\/servers\/[^/]+\/(?:reboot\/soft|action\/reboot\/soft)(?:\?|$)/;

/**
 * 모니터링 탭(인스턴스 상세 화면)에 있는 채로 리부트하면, 상태 대기가 상세 화면 주소도 "인스턴스 목록"으로 보고
 * 목록 행을 못 찾은 채 3분을 기다린다. 반드시 인스턴스 목록으로 나온 뒤 소프트 리부트한다.
 */
async function softRebootFromList(page: Page, instanceName: string): Promise<void> {
  await openInstanceListByMenu(page);
  await performInstancePowerAction(page, instanceName, SOFT_REBOOT_ACTION, SOFT_REBOOT_PATH, /ACTIVE|활성/i);
}

function requireGuestAccount(tcId: string): { guestUsername: string; guestPassword: string } {
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error(`${tcId} 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.`);
  }
  return { guestUsername, guestPassword };
}

/** 웹콘솔에 들어가 main.sh 8→2로 CPU 부하를 건다(단계 2개). */
async function startCpuLoad(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  session: DashboardLoadSession,
  tcId: string,
  stepNumber: () => number,
  total: number,
): Promise<void> {
  const { guestUsername, guestPassword } = requireGuestAccount(tcId);
  const { instanceName } = session;
  await session.consolePage?.close().catch(() => undefined);
  session.consolePage = await step(stepNumber(), total, '인스턴스 웹콘솔 진입', async () => {
    const currentRow = await findInstanceRow(page, instanceName);
    return openPreparedGuestConsole(
      page,
      context,
      instanceName,
      currentRow,
      guestUsername,
      guestPassword,
    );
  });

  await step(stepNumber(), total, 'CPU 부하 실행', async () => {
    const consolePage = session.consolePage as Page;
    session.loadStarted = true;
    await runGuestConsoleCommands(consolePage, ['bash main.sh']);
    await runGuestConsoleCommands(consolePage, ['8']);
    await runGuestConsoleCommands(consolePage, ['2']);
    await captureStep(consolePage, testInfo, `${tcId}-load-command`);
  }, session.consolePage);
}

/**
 * INT-CON-025 대시보드 CPU 자원 변동 확인.
 * 부하 전 사용량 → 웹콘솔에서 main.sh 8→2(CPU 부하) → 대시보드 「프로젝트 가상 CPU 할당량」 순위에 반영될 때까지 확인.
 * 부하 전 모니터링 탭 CPU 값은 026이 쓰도록 같이 기록해 둔다(읽지 못해도 025 판정에는 쓰지 않는다).
 * 대시보드 Top 10이 새로고침 후에도 비어 있으면 부하 없이 1단계에서 FAIL한다(026은 필요하면 직접 부하를 건다).
 * 부하는 끄지 않고 026으로 넘긴다(리부트는 026, 중간 실패 시 정리는 cleanupDashboardLoad).
 */
export async function verifyDashboardCpuResourceChange(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  session: DashboardLoadSession,
): Promise<void> {
  requireGuestAccount('INT-CON-025');
  const { instanceName } = session;

  await step(1, 4, '부하 전 자원 사용량 확인', async () => {
    const instanceRow = await findInstanceRow(page, instanceName);
    await expect(instanceRow).toContainText(/ACTIVE|활성/i);
    await expect(instanceRow).toContainText(/RUNNING|실행|가동/i);

    // 026용 기준값. 부하를 걸기 전에만 읽을 수 있어 여기서 읽되, 실패해도 025는 계속하고 026에서 FAIL 사유로 쓴다.
    try {
      await verifyInstanceMonitoring(page, instanceName);
      session.baselineMonitoringCpu = await readBaselineCpuUsage(page);
    } catch (error) {
      session.monitoringBaselineError = error;
    }

    const dashboardLabel = `대시보드 「${rankingTitle(DASHBOARD_CPU_RANKING_TITLE)}」 Top 10`;
    const dashboardNoData = new Error(
      `${dashboardLabel}에 새로고침 후에도 데이터가 없습니다(Prometheus 지표 수집 확인 필요).`,
    );
    const readDashboardState = (timeout: number) => dashboardCpuRankingState(page, timeout);
    await openContrabassDashboardByMenu(page);
    await waitForContrabassDashboardSurface(page);
    if (await stillNoDataAfterRefresh(page, readDashboardState, dashboardLabel)) throw dashboardNoData;
    // 데이터를 확인한 화면에서 바로 기준값을 읽는다(추가 새로고침이 임시 빈 상태를 만들어 오판하지 않게).
    await waitForDashboardInstanceRankingReady(page, instanceName);
    session.baselineDashboardCpu = await readDashboardCpuRanking(page, instanceName);
    detail({
      instance: instanceName,
      project: TEST_ENV.projectName,
      monitoringCpu: session.baselineMonitoringCpu === undefined
        ? '확인 실패(INT-CON-026에서 판정)'
        : `${session.baselineMonitoringCpu}%`,
      dashboardCpu: `${session.baselineDashboardCpu}%`,
    });
    await captureStep(page, testInfo, 'INT-CON-025-before-load');
  });

  let stepNo = 1;
  await startCpuLoad(page, context, testInfo, session, 'INT-CON-025', () => ++stepNo, 4);

  await step(4, 4, '부하 반영 확인', async () => {
    await page.bringToFront();
    const baselineCpu = session.baselineDashboardCpu as number;
    await verifyDashboard(page, instanceName);
    session.loadedDashboardCpu = await waitForDashboardCpuRanking(
      page,
      instanceName,
      'CPU 부하가 대시보드 「프로젝트 가상 CPU 할당량」에 반영되기를 기다리고 있습니다.',
      `5분 안에 대시보드 「프로젝트 가상 CPU 할당량」 순위의 CPU 사용률이 부하 전(${baselineCpu}%)보다 `
        + `${DASHBOARD_CPU_RISE_PERCENT_POINTS}%p 이상 오르지 않았습니다`,
      current => current >= baselineCpu + DASHBOARD_CPU_RISE_PERCENT_POINTS,
    );
    detail({
      dashboardCpu: `${session.loadedDashboardCpu}%`,
      riseFromBaseline: `${DASHBOARD_CPU_RISE_PERCENT_POINTS}%p 이상`,
    });
    await captureStep(page, testInfo, 'INT-CON-025-dashboard-under-load');
  });
}

/** 모니터링 탭 아래쪽(메모리·네트워크 현황 등)도 남기도록 본문을 내려 한 장 더 캡처한다. */
async function captureMonitoringBelow(page: Page, testInfo: TestInfo, name: string): Promise<void> {
  const main = page.locator('main').filter({ visible: true }).last();
  const box = await main.boundingBox();
  if (!box) return;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.wheel(0, 1_500);
  await page.waitForTimeout(1_000);
  await captureStep(page, testInfo, name);
  await page.mouse.wheel(0, -3_000);
}

/**
 * INT-CON-026 인스턴스 모니터링 정보 조회 및 연동 정합성 검증.
 * 모니터링 탭 데이터·부하 전 값 확인 → (025 부하가 없으면 직접 웹콘솔에서 main.sh 8→2) →
 * 모니터링 탭 값 상승 → 소프트 리부트로 부하 종료 → 값 감소(정상 변동) 확인.
 * 모니터링 탭이 새로고침 후에도 비어 있으면 부하 없이 1단계에서 FAIL한다.
 */
export async function verifyInstanceMonitoringChange(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  session: DashboardLoadSession,
): Promise<void> {
  const { instanceName } = session;
  const reuseLoad = session.loadStarted;
  const total = reuseLoad ? 5 : 7;
  let stepNo = 0;
  const next = () => ++stepNo;

  const baselineMonitoringCpu = await step(next(), total, '모니터링 데이터·부하 전 값 확인', async () => {
    if (session.monitoringBaselineError !== undefined) {
      // 026 실패 증적이 모니터링 탭을 담도록 화면을 옮긴 뒤, 025 1단계에서 본 실패 사유로 FAIL한다.
      // 화면 이동이 실패해도 원래 실패 사유를 유지한다.
      await page.bringToFront()
        .then(() => verifyInstanceMonitoring(page, instanceName))
        .catch(() => undefined);
      throw session.monitoringBaselineError;
    }
    if (session.baselineMonitoringCpu === undefined) {
      // 025가 모니터링 확인 전에 멈췄다(부하도 아직 없음). 지금 직접 읽는다.
      await page.bringToFront();
      await verifyInstanceMonitoring(page, instanceName);
      session.baselineMonitoringCpu = await readBaselineCpuUsage(page);
    }
    detail({
      instance: instanceName,
      monitoringCpu: `${session.baselineMonitoringCpu}%`,
      load: reuseLoad ? 'INT-CON-025 부하 이어받음' : 'INT-CON-026에서 직접 실행',
    });
    return session.baselineMonitoringCpu;
  });

  if (!reuseLoad) {
    await startCpuLoad(page, context, testInfo, session, 'INT-CON-026', next, total);
  }

  const loadedCpu = await step(next(), total, '부하 중 모니터링 값 상승 확인', async () => {
    await page.bringToFront();
    await verifyInstanceMonitoring(page, instanceName);
    const usage = await waitForCpuUsage(
      page,
      'CPU 부하가 모니터링 지표에 반영되기를 기다리고 있습니다.',
      '5분 안에 모니터링 CPU 사용률이 90% 이상으로 오르지 않았습니다',
      current => current >= 90,
    );
    await captureStep(page, testInfo, 'INT-CON-026-monitoring-under-load');
    await captureMonitoringBelow(page, testInfo, 'INT-CON-026-monitoring-under-load-bottom');
    detail({ instance: instanceName, cpu: `${baselineMonitoringCpu}% → ${usage}%` });
    return usage;
  });

  await step(next(), total, '소프트 리부트로 부하 종료', async () => {
    await session.consolePage?.close().catch(() => undefined);
    session.consolePage = undefined;
    await softRebootFromList(page, instanceName);
    session.rebooted = true;
  });

  const recoveredCpu = await step(next(), total, '리부트 후 모니터링 값 감소 확인', async () => {
    await verifyInstanceMonitoring(page, instanceName);
    const usage = await waitForCpuUsage(
      page,
      '소프트 리부트 후 CPU 지표가 정상화되기를 기다리고 있습니다.',
      '소프트 리부트 후 5분 안에 모니터링 CPU 사용률이 30% 이하로 내려가지 않았습니다',
      current => current <= 30,
    );
    await captureStep(page, testInfo, 'INT-CON-026-monitoring-after-reboot');
    detail({ cpu: `${usage}%` });
    return usage;
  });

  await step(next(), total, '모니터링 변동 판정', async () => {
    const trend = `${baselineMonitoringCpu}% → ${loadedCpu}% → ${recoveredCpu}%`;
    detail({ cpu: trend });
    expect(
      loadedCpu > baselineMonitoringCpu && recoveredCpu < loadedCpu,
      `모니터링 CPU 사용률이 부하 시 오르고 리부트 후 내려가야 합니다: ${trend}`,
    ).toBe(true);
    await captureStep(page, testInfo, 'INT-CON-026-success');
  });
}

/** 025·026 중간에 실패해도 콘솔을 닫고, 부하가 켜진 채면 소프트 리부트로 끈다. */
export async function cleanupDashboardLoad(page: Page, session: DashboardLoadSession): Promise<void> {
  await session.consolePage?.close().catch(() => undefined);
  session.consolePage = undefined;
  if (!session.loadStarted || session.rebooted) return;
  console.log(` >> ${session.instanceName} 부하가 남아 있어 소프트 리부트로 정리합니다.`);
  try {
    await softRebootFromList(page, session.instanceName);
    session.rebooted = true;
  } catch (error) {
    console.log(` >> 부하 정리 리부트 실패: ${error instanceof Error ? error.message.split('\n')[0] : String(error)}`);
  }
}
