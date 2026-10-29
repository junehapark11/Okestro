import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/log/contrabass-run-log';
import { captureStep, clickMenuItem } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { waitForContrabassReady } from '../../ui/screen';
import {
  findInstanceRow,
  openInstanceDetailTab,
  performInstancePowerAction,
} from '../../support/nova-instance';
import {
  openPreparedGuestConsole,
  runGuestConsoleCommands,
} from '../../support/console';

/** 왼쪽 메뉴를 이용해 CONTRABASS 대시보드로 이동한다. */
async function openContrabassDashboardByMenu(page: Page): Promise<void> {
  const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
  if (pathname !== '/contrabass/dashboard') {
    await clickMenuItem(page, '대시보드');
  }
  await waitForContrabassReady(page);
  await expect(page.getByText(/가상\s*자원\s*개요|Virtual\s*Resource/i).first())
    .toBeVisible({ timeout: 60_000 });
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
const DASHBOARD_MEMORY_RISE_PERCENT_POINTS = 10;
const DASHBOARD_CPU_RECOVERY_PERCENT_POINTS = 5;
const DASHBOARD_MEMORY_RECOVERY_PERCENT_POINTS = 1;

type DashboardResourceUsage = {
  cpu: number;
  memory: number;
};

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

async function verifyDashboard(page: Page): Promise<void> {
  await openContrabassDashboardByMenu(page);
  await expect(page.getByText(/^프로젝트 가상 CPU 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: METRIC_UI_MAX_MS });
  await expect(page.getByText(/^프로젝트 가상 Memory 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: METRIC_UI_MAX_MS });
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
    throw new Error(
      `INT-CON-025 | 대시보드 ${String(title)} 순위 표에 ${instanceName} 행이 없습니다.`,
    );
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

async function readDashboardResourceUsage(
  page: Page,
  instanceName: string,
): Promise<DashboardResourceUsage> {
  return {
    cpu: await readDashboardRankingUsage(
      page,
      instanceName,
      /^프로젝트 가상 CPU 할당량$/,
    ),
    memory: await readDashboardRankingUsage(
      page,
      instanceName,
      /^프로젝트 가상 Memory 할당량$/,
    ),
  };
}

async function waitForDashboardResourceUsage(
  page: Page,
  instanceName: string,
  message: string,
  predicate: (usage: DashboardResourceUsage) => boolean,
): Promise<DashboardResourceUsage> {
  const removeOverlay = await showMetricWaitOverlay(
    page,
    message,
  );
  let usage: DashboardResourceUsage = { cpu: 0, memory: 0 };
  try {
    await expect.poll(async () => {
      await refreshContrabassDashboard(page);
      usage = await readDashboardResourceUsage(page, instanceName);
      return predicate(usage);
    }, {
      timeout: METRIC_POLL_MAX_MS,
      intervals: [5_000],
      message,
    }).toBe(true);
  } finally {
    await removeOverlay();
  }
  return usage;
}

async function verifyInstanceMonitoring(page: Page, instanceName: string): Promise<void> {
  await openInstanceDetailTab(page, instanceName, /모니터링(?:\s*정보)?|Monitoring/i);
  await visibleMetricSurface(page);
}

export async function verifyDashboardCpuResourceChange(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error('INT-CON-025 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const baselineDashboardUsage = await step(1, 6, '부하 전 자원 사용량 확인', async () => {
    const instanceRow = await findInstanceRow(page, instanceName);
    await expect(instanceRow).toContainText(/ACTIVE|활성/i);
    await expect(instanceRow).toContainText(/RUNNING|실행|가동/i);

    await verifyInstanceMonitoring(page, instanceName);
    await readCurrentCpuUsage(page);
    await verifyDashboard(page);
    await refreshContrabassDashboard(page);
    const usage = await readDashboardResourceUsage(page, instanceName);
    detail({ instance: instanceName, project: TEST_ENV.projectName, cpu: `${usage.cpu}%`, memory: `${usage.memory}%` });
    await captureStep(page, testInfo, 'INT-CON-025-before-load');
    return usage;
  });

  const consolePage = await step(2, 6, '인스턴스 웹콘솔 진입', async () => {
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
  try {
    await step(3, 6, 'CPU 부하 실행', async () => {
      await runGuestConsoleCommands(consolePage, ['bash main.sh']);
      await runGuestConsoleCommands(consolePage, ['8']);
      await runGuestConsoleCommands(consolePage, ['2']);
      await captureStep(consolePage, testInfo, 'INT-CON-025-load-command');
    });

    const loadedDashboardUsage = await step(4, 6, '부하 반영 확인', async () => {
      await page.bringToFront();
      await verifyInstanceMonitoring(page, instanceName);
      await waitForCpuUsage(
        page,
        'CPU 부하가 모니터링 지표에 반영되기를 기다리고 있습니다.',
        usage => usage >= 90,
      );
      await captureStep(page, testInfo, 'INT-CON-025-instance-monitoring-under-load');

      await verifyDashboard(page);
      const usage = await waitForDashboardResourceUsage(
        page,
        instanceName,
        'CPU와 Memory 부하가 대시보드 가상 자원 개요에 반영되기를 기다리고 있습니다.',
        current => (
          current.cpu >= baselineDashboardUsage.cpu + DASHBOARD_CPU_RISE_PERCENT_POINTS
          && current.memory >= baselineDashboardUsage.memory + DASHBOARD_MEMORY_RISE_PERCENT_POINTS
        ),
      );
      detail({ cpu: `${usage.cpu}%`, memory: `${usage.memory}%` });
      await captureStep(page, testInfo, 'INT-CON-025-dashboard-under-load');
      return usage;
    });

    await step(5, 6, '소프트 리부트 확인', () => performInstancePowerAction(
      page,
      instanceName,
      /소프트 리부트|Soft Reboot/i,
      /\/compute\/servers\/[^/]+\/(?:reboot\/soft|action\/reboot\/soft)(?:\?|$)/,
      /ACTIVE|활성/i,
    ));

    await step(6, 6, '리부트 후 자원 사용량 확인', async () => {
      await verifyInstanceMonitoring(page, instanceName);
      await waitForCpuUsage(
        page,
        '소프트 리부트 후 CPU 지표가 정상화되기를 기다리고 있습니다.',
        usage => usage <= 30,
      );
      await captureStep(page, testInfo, 'INT-CON-025-after-reboot');

      await verifyDashboard(page);
      await waitForDashboardResourceUsage(
        page,
        instanceName,
        '소프트 리부트 후 대시보드 가상 자원 사용량이 정상화되기를 기다리고 있습니다.',
        usage => (
          usage.cpu <= loadedDashboardUsage.cpu - DASHBOARD_CPU_RECOVERY_PERCENT_POINTS
          && usage.memory <= loadedDashboardUsage.memory - DASHBOARD_MEMORY_RECOVERY_PERCENT_POINTS
        ),
      );
      await captureStep(page, testInfo, 'INT-CON-025-success');
    });
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}
