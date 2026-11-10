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
    message: 'INT-CON-025 | 대시보드가 표시될 때까지 기다리는 중(카드·자리표시 로딩)…',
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
    message: `INT-CON-025 | 대시보드 순위 표에 ${instanceName} 지표가 표시될 때까지 기다립니다.`,
  }).toBe(true);
}

async function waitForMetricCardsIdle(page: Page, timeoutMs = 60_000): Promise<void> {
  await expect.poll(async () => page.locator('.ant-card-loading:visible').count(), {
    timeout: timeoutMs,
    intervals: [250, 500, 1_000],
    message: '지표 카드 로딩(ant-card-loading)이 끝나야 새로고침할 수 있습니다.',
  }).toBe(0);
}

async function clickMetricRefresh(page: Page): Promise<void> {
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

  await expect(refresh).toBeVisible({ timeout: 30_000 });
  await waitForMetricCardsIdle(page);
  await expect(refresh).toBeEnabled({ timeout: 60_000 });
  await refresh.scrollIntoViewIfNeeded();

  let clicked = false;
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      await refresh.click({ timeout: 15_000, force: attempt > 1 });
      clicked = true;
      break;
    } catch (error) {
      if (attempt >= 3) throw error;
      await page.waitForTimeout(1_000);
      await waitForMetricCardsIdle(page, 30_000).catch(() => undefined);
      await expect(refresh).toBeEnabled({ timeout: 30_000 });
    }
  }
  if (!clicked) {
    throw new Error('INT-CON-025 | 지표 새로고침 버튼을 클릭하지 못했습니다.');
  }

  await expect(refresh).toBeEnabled({ timeout: 60_000 });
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
        ? 'INT-CON-025 | 모니터링 탭은 열려 있으나 「현재 가상 CPU 사용률」 영역이 1분 안에 나타나지 않았습니다. UI/버전 차이 또는 탭 로딩 실패를 확인하세요.'
        : 'INT-CON-025 | 인스턴스 모니터링 탭 또는 CPU 사용률 영역이 1분 안에 보이지 않았습니다.',
    );
  }
  const card = label.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-card ")][1]',
  );
  await expect(card).toBeVisible({ timeout: METRIC_UI_MAX_MS });
  const cardText = (await card.innerText()).replace(/\s+/g, ' ').trim();
  if (/데이터가 없습니다|no data/i.test(cardText) && !/(\d+(?:\.\d+)?)\s*%/.test(cardText)) {
    throw new Error(
      'INT-CON-025 | CPU 모니터링 카드는 있으나 아직 수집된 지표가 없습니다(「데이터가 없습니다」). 에이전트/수집 주기 또는 VM 부하 스크립트를 확인하세요.',
    );
  }
  try {
    await expect(card).not.toHaveClass(/ant-card-loading/, { timeout: METRIC_UI_MAX_MS });
  } catch {
    throw new Error(
      'INT-CON-025 | CPU 모니터링 카드 로딩(ant-card-loading)이 1분 안에 끝나지 않았습니다.',
    );
  }

  let usage: number | undefined;
  await expect.poll(async () => {
    const text = (await card.innerText()).replace(/\s+/g, ' ').trim();
    if (/데이터가 없습니다|no data/i.test(text)) return false;
    const match = text.match(/(\d+(?:\.\d+)?)\s*%/);
    usage = match ? Number.parseFloat(match[1]) : undefined;
    return usage !== undefined;
  }, {
    timeout: METRIC_POLL_MAX_MS,
    intervals: [2_000, 3_000, 5_000],
    message: 'INT-CON-025 | 5분 안에 현재 가상 CPU 사용률(%)을 읽지 못했습니다.',
  }).toBe(true);
  return usage as number;
}

async function waitForCpuUsage(
  page: Page,
  message: string,
  predicate: (usage: number) => boolean,
  timeout = METRIC_POLL_MAX_MS,
): Promise<number> {
  const removeOverlay = await showMetricWaitOverlay(page, message);
  let usage = 0;
  try {
    await expect.poll(async () => {
      await refreshInstanceMonitoring(page);
      usage = await readCurrentCpuUsage(page);
      return predicate(usage);
    }, {
      timeout,
      intervals: [5_000],
      message,
    }).toBe(true);
  } finally {
    await removeOverlay();
  }
  return usage;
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
      `INT-CON-025 | 대시보드 ${String(title)}에 ${instanceName}은 있으나 수집 데이터가 없습니다.`,
    );
  }
  const match = rowText.match(/(\d+(?:\.\d+)?)\s*%/);
  if (!match) {
    throw new Error(
      `INT-CON-025 | ${String(title)} 순위에서 ${instanceName}의 % 값을 읽지 못했습니다: ${rowText}`,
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
  message: string,
  predicate: (cpu: number) => boolean,
): Promise<number> {
  const removeOverlay = await showMetricWaitOverlay(
    page,
    message,
  );
  let cpu = 0;
  try {
    await expect.poll(async () => {
      await refreshContrabassDashboard(page);
      cpu = await readDashboardCpuRanking(page, instanceName);
      return predicate(cpu);
    }, {
      timeout: METRIC_POLL_MAX_MS,
      intervals: [5_000],
      message,
    }).toBe(true);
  } finally {
    await removeOverlay();
  }
  return cpu;
}

async function verifyInstanceMonitoring(page: Page, instanceName: string): Promise<void> {
  await openInstanceDetailTab(page, instanceName, /모니터링(?:\s*정보)?|Monitoring/i);
  await visibleMetricSurface(page);
}

/** 025 → 026 사이에 이어지는 부하 상태. 두 TC가 같은 부하를 보고 판정한다. */
export type DashboardLoadSession = {
  instanceName: string;
  consolePage?: Page;
  loadStarted: boolean;
  rebooted: boolean;
  baselineMonitoringCpu?: number;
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

/**
 * INT-CON-025 대시보드 CPU 자원 변동 확인.
 * 부하 전 사용량 → 웹콘솔에서 main.sh 8→2(CPU 부하) → 대시보드 「프로젝트 가상 CPU 할당량」 순위에 반영될 때까지 확인.
 * 부하 전 모니터링 탭 CPU 값은 026이 쓰도록 같이 기록해 둔다.
 * 부하는 끄지 않고 026으로 넘긴다(리부트는 026, 중간 실패 시 정리는 cleanupDashboardLoad).
 */
export async function verifyDashboardCpuResourceChange(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  session: DashboardLoadSession,
): Promise<void> {
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error('INT-CON-025 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }
  const { instanceName } = session;

  await step(1, 4, '부하 전 자원 사용량 확인', async () => {
    const instanceRow = await findInstanceRow(page, instanceName);
    await expect(instanceRow).toContainText(/ACTIVE|활성/i);
    await expect(instanceRow).toContainText(/RUNNING|실행|가동/i);

    await verifyInstanceMonitoring(page, instanceName);
    session.baselineMonitoringCpu = await readCurrentCpuUsage(page);
    await verifyDashboard(page, instanceName);
    await refreshContrabassDashboard(page);
    session.baselineDashboardCpu = await readDashboardCpuRanking(page, instanceName);
    detail({
      instance: instanceName,
      project: TEST_ENV.projectName,
      monitoringCpu: `${session.baselineMonitoringCpu}%`,
      dashboardCpu: `${session.baselineDashboardCpu}%`,
    });
    await captureStep(page, testInfo, 'INT-CON-025-before-load');
  });

  session.consolePage = await step(2, 4, '인스턴스 웹콘솔 진입', async () => {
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

  await step(3, 4, 'CPU 부하 실행', async () => {
    const consolePage = session.consolePage as Page;
    session.loadStarted = true;
    await runGuestConsoleCommands(consolePage, ['bash main.sh']);
    await runGuestConsoleCommands(consolePage, ['8']);
    await runGuestConsoleCommands(consolePage, ['2']);
    await captureStep(consolePage, testInfo, 'INT-CON-025-load-command');
  });

  await step(4, 4, '부하 반영 확인', async () => {
    await page.bringToFront();
    const baselineCpu = session.baselineDashboardCpu as number;
    await verifyDashboard(page, instanceName);
    session.loadedDashboardCpu = await waitForDashboardCpuRanking(
      page,
      instanceName,
      'CPU 부하가 대시보드 「프로젝트 가상 CPU 할당량」에 반영되기를 기다리고 있습니다.',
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
 * 025가 건 부하(main.sh 8→2)로 인스턴스 상세 > 모니터링 탭 값이 실제로 오르고,
 * 소프트 리부트로 부하를 끈 뒤 다시 내려가는지(정상 변동) 확인한다.
 */
export async function verifyInstanceMonitoringChange(
  page: Page,
  testInfo: TestInfo,
  session: DashboardLoadSession,
): Promise<void> {
  const { instanceName, baselineMonitoringCpu } = session;
  if (!session.loadStarted || baselineMonitoringCpu === undefined) {
    throw new Error('INT-CON-025에서 부하 전 모니터링 값을 확보하지 못했거나 부하를 걸지 못했습니다. 025 실패 원인을 먼저 확인하세요.');
  }

  const loadedCpu = await step(1, 4, '부하 중 모니터링 값 상승 확인', async () => {
    await page.bringToFront();
    await verifyInstanceMonitoring(page, instanceName);
    const usage = await waitForCpuUsage(
      page,
      'CPU 부하가 모니터링 지표에 반영되기를 기다리고 있습니다.',
      current => current >= 90,
    );
    await captureStep(page, testInfo, 'INT-CON-026-monitoring-under-load');
    await captureMonitoringBelow(page, testInfo, 'INT-CON-026-monitoring-under-load-bottom');
    detail({ instance: instanceName, cpu: `${baselineMonitoringCpu}% → ${usage}%` });
    return usage;
  });

  await step(2, 4, '소프트 리부트로 부하 종료', async () => {
    await session.consolePage?.close().catch(() => undefined);
    session.consolePage = undefined;
    await softRebootFromList(page, instanceName);
    session.rebooted = true;
  });

  const recoveredCpu = await step(3, 4, '리부트 후 모니터링 값 감소 확인', async () => {
    await verifyInstanceMonitoring(page, instanceName);
    const usage = await waitForCpuUsage(
      page,
      '소프트 리부트 후 CPU 지표가 정상화되기를 기다리고 있습니다.',
      current => current <= 30,
    );
    await captureStep(page, testInfo, 'INT-CON-026-monitoring-after-reboot');
    detail({ cpu: `${usage}%` });
    return usage;
  });

  await step(4, 4, '모니터링 변동 판정', async () => {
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
