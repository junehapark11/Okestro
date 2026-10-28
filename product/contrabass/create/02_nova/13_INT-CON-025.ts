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
  loginGuestConsole,
  openInstanceWebConsole,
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
  const refresh = await semanticRefresh.isVisible().catch(() => false)
    ? semanticRefresh
    : textRefresh;

  await expect(refresh).toBeVisible({ timeout: 30_000 });
  await expect(refresh).toBeEnabled({ timeout: 60_000 });
  await refresh.click();
  await expect(refresh).toBeEnabled({ timeout: 60_000 });
  await expect.poll(async () => page.locator('.ant-card-loading:visible').count(), {
    timeout: 60_000,
    intervals: [250, 500, 1_000],
    message: '인스턴스 모니터링 지표 새로고침이 완료되어야 합니다.',
  }).toBe(0);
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
  await expect(label).toBeVisible({ timeout: 60_000 });
  const card = label.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-card ")][1]',
  );
  await expect(card).toBeVisible({ timeout: 60_000 });
  await expect(card).not.toHaveClass(/ant-card-loading/, { timeout: 60_000 });

  let usage: number | undefined;
  await expect.poll(async () => {
    const match = (await card.innerText()).match(/(\d+(?:\.\d+)?)\s*%/);
    usage = match ? Number.parseFloat(match[1]) : undefined;
    return usage !== undefined;
  }, {
    timeout: 60_000,
    intervals: [500, 1_000, 2_000],
    message: '인스턴스 모니터링 화면에서 현재 가상 CPU 사용률을 읽어야 합니다.',
  }).toBe(true);
  return usage as number;
}

async function waitForCpuUsage(
  page: Page,
  message: string,
  predicate: (usage: number) => boolean,
  timeout = 6 * 60_000,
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
  await expect(cpuText.first()).toBeVisible({ timeout: 60_000 });
  return cpuText.first();
}

async function verifyDashboard(page: Page): Promise<void> {
  await openContrabassDashboardByMenu(page);
  await expect(page.getByText(/^프로젝트 가상 CPU 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: 60_000 });
  await expect(page.getByText(/^프로젝트 가상 Memory 할당량$/).filter({ visible: true }).first())
    .toBeVisible({ timeout: 60_000 });
}

async function readDashboardRankingUsage(
  page: Page,
  instanceName: string,
  title: RegExp,
): Promise<number> {
  const heading = page.getByText(title).filter({ visible: true }).first();
  await expect(heading).toBeVisible({ timeout: 60_000 });
  const panel = heading.locator(
    'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-col ")][1]',
  );
  const row = panel.locator('tbody tr').filter({ hasText: instanceName }).first();
  await expect(row).toBeVisible({ timeout: 60_000 });
  const match = (await row.innerText()).match(/(\d+(?:\.\d+)?)\s*%/);
  if (!match) {
    throw new Error(`${String(title)} 사용량 순위에서 ${instanceName}의 비율을 읽지 못했습니다.`);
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
      timeout: 6 * 60_000,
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
    return openInstanceWebConsole(page, context, instanceName, currentRow);
  });
  try {
    await step(3, 6, 'CPU 부하 실행', async () => {
      await loginGuestConsole(consolePage, guestUsername, guestPassword);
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
