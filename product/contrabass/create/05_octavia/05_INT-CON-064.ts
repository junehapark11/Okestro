import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { generateResourceName, IDS_KEYS, requireIdsEnv } from '../../support/env';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { findTableRow } from '../../ui/table';
import { clickListCreate, selectByLabel } from '../../ui/form';
import { openLoadBalancerList, waitLoadBalancerReady } from './octavia-ui';

const METRIC_TIMEOUT_MS = 10 * 60_000;

/** 로드밸런서 목록에서 이름을 눌러 상세로 들어가고, 지정한 탭을 연다. */
async function openLoadBalancerTab(page: Page, lbName: string, tabName: '리스너' | '모니터링'): Promise<void> {
  await openLoadBalancerList(page);
  const row = await findTableRow(page, lbName);
  await row.getByText(lbName, { exact: true }).first().click();
  const tab = page.getByRole('tab', { name: tabName, exact: true }).first();
  await expect(tab).toBeVisible({ timeout: 20_000 });
  await tab.click();
  await expect(tab).toHaveAttribute('aria-selected', 'true');
  await waitForContrabassListReady(page);
}

/** 프로토콜 포트가 "중복된 포트번호 입니다."면 1씩 올려 비어 있는 포트를 고른다. */
async function chooseFreePort(page: Page): Promise<string> {
  const portInput = page.locator('.ant-form-item, .form-item').filter({ hasText: '프로토콜 포트' }).locator('input').first();
  await expect(portInput).toBeVisible({ timeout: 15_000 });
  const duplicate = page.getByText(/중복된 포트번호/).first();
  for (let attempt = 0; attempt < 30; attempt += 1) {
    await page.waitForTimeout(500);
    if (!await duplicate.isVisible().catch(() => false)) return portInput.inputValue();
    const next = String(Number(await portInput.inputValue()) + 1);
    await portInput.fill(next);
    await portInput.press('Tab');
  }
  throw new Error('[INT-CON-064] 비어 있는 프로토콜 포트를 찾지 못했습니다.');
}

/** 리스너 탭 > 생성 → 이름 입력, 프로토콜 PROMETHEUS, 포트 확인 → 제출. */
async function createPrometheusListener(page: Page, testInfo: TestInfo, lbName: string): Promise<string> {
  await openLoadBalancerTab(page, lbName, '리스너');
  await clickListCreate(page);
  await expect(page.getByText('프로토콜 포트').first()).toBeVisible({ timeout: 20_000 });

  const listenerName = generateResourceName('lsn-prom');
  await page.getByPlaceholder(/이름을 입력해 주세요/).first().fill(listenerName);
  await selectByLabel(page, /프로토콜/, 'PROMETHEUS');
  await expect(page.getByText(/Prometheus의 경우 풀, 풀멤버, 헬스체크 생성을 할 수 없습니다/).first()).toBeVisible({ timeout: 10_000 });
  const port = await chooseFreePort(page);
  console.log(`[INT-CON-064] ${lbName}에 ${listenerName} 생성 (PROMETHEUS, 포트 ${port})`);
  detail({ port });
  await captureStep(page, testInfo, 'INT-CON-064-01-listener-form');

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST' && /listener/i.test(response.url())
  ), { timeout: 60_000 });
  await page.getByRole('button', { name: '제출', exact: true }).filter({ visible: true }).last().click();
  await assertContrabassResponse(await responsePromise, `${listenerName} Prometheus 리스너 생성`);
  return listenerName;
}

type MonitoringValues = {
  cpu?: number;
  memory?: number;
  connections?: number;
  tlsConnections?: number;
  httpRequests?: number;
};

/**
 * 모니터링 탭 글자에서 자원 사용률과 최댓값 지표 수치를 읽는다.
 * 'main, .content' 첫 요소는 빈 main#archive라 화면 전체(body)에서 읽는다.
 * 화면 글자(innerText)에서 못 찾은 값은 요소 원문(textContent)에서 다시 찾는다(도넛 그래프 숫자 등).
 */
async function readMonitoringValues(page: Page): Promise<MonitoringValues> {
  const body = page.locator('body');
  const visibleText = (await body.innerText().catch(() => '')).replace(/\s+/g, ' ');
  const rawText = (await body.textContent().catch(() => '') ?? '').replace(/\s+/g, ' ');
  const number = (pattern: RegExp): number | undefined => {
    const match = visibleText.match(pattern) ?? rawText.match(pattern);
    return match ? Number(match[1]) : undefined;
  };
  return {
    cpu: number(/가상 CPU 사용률\s*([\d.]+)\s*%/),
    memory: number(/가상 메모리 사용률\s*([\d.]+)\s*%/),
    connections: number(/초당 연결 수\s*([\d.]+)/),
    tlsConnections: number(/초당 TLS 연결 수\s*([\d.]+)/),
    httpRequests: number(/초당 HTTP 요청 수\s*([\d.]+)/),
  };
}

function describe(values: MonitoringValues): string {
  return `CPU ${values.cpu ?? '-'}%, 메모리 ${values.memory ?? '-'}%, 초당 연결 ${values.connections ?? '-'}, TLS ${values.tlsConnections ?? '-'}, HTTP ${values.httpRequests ?? '-'}`;
}

/**
 * 모니터링 탭에서 자원 사용률 정보가 나올 때까지 기다린다.
 * 기준: 가상 CPU·메모리 사용률 또는 최댓값 지표(초당 연결·TLS·HTTP) 중 하나라도 0보다 커지면 수집된 것으로 본다.
 */
async function waitForMonitoringMetrics(page: Page, testInfo: TestInfo, lbName: string): Promise<void> {
  await openLoadBalancerTab(page, lbName, '모니터링');
  const monitoringTab = page.getByRole('tab', { name: '모니터링', exact: true }).first();
  const detailTab = page.getByRole('tab', { name: '세부 정보', exact: true }).first();

  let last: MonitoringValues = {};
  await expect.poll(async () => {
    last = await readMonitoringValues(page);
    const collected = Object.values(last).some(value => typeof value === 'number' && value > 0);
    if (!collected) {
      console.log(`[INT-CON-064] 모니터링 수집 대기: ${describe(last)}`);
      // 탭을 다시 열어 최신 값을 불러온다.
      if (await detailTab.isVisible().catch(() => false)) await detailTab.click();
      await monitoringTab.click();
      await waitForContrabassListReady(page);
    }
    return collected;
  }, {
    timeout: METRIC_TIMEOUT_MS,
    intervals: [15_000, 30_000],
    message: `${lbName} 모니터링 자원 사용률·최댓값 지표가 수집되지 않았습니다.`,
  }).toBe(true);

  console.log(`[INT-CON-064] 모니터링 수집 확인: ${describe(last)}`);
  detail({ metrics: describe(last) });
  // 모니터링 화면 아래쪽 "최댓값 지표"가 잘리지 않도록, 지표 수치(초당 연결 수 등)가 화면 아래쪽에 오게 스크롤한 뒤 캡처한다.
  const maxMetricLabel = page.getByText(/초당 HTTP 요청 수|초당 연결 수/).last();
  if (await maxMetricLabel.isVisible().catch(() => false)) {
    await maxMetricLabel.evaluate(element => {
      const card = element.closest('.ant-card, .ant-col, .ant-flex') ?? element;
      card.scrollIntoView({ block: 'end' });
    });
    await page.waitForTimeout(500);
  }
  await captureStep(page, testInfo, 'INT-CON-064-02-monitoring');
}

/**
 * 임계치 로드밸런서(lbt)에 PROMETHEUS 리스너를 추가하고 모니터링 수치가 나오는지 확인한다.
 * lbt는 INT-CON-036이 만든다(ids.env PW_OCTAVIA_THRESHOLD_LB_NAME). 리스너는 로드밸런서 삭제 시 함께 지워진다.
 */
export async function addPrometheusListenerAndCheckMonitoring(page: Page, testInfo: TestInfo): Promise<void> {
  const lbName = requireIdsEnv(IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME);
  await step(1, 3, '로드밸런서 ACTIVE 확인', async () => {
    detail({ loadBalancer: lbName });
    // PENDING 중인 로드밸런서에는 리스너를 추가할 수 없으므로 프로비저닝 ACTIVE를 먼저 확인한다.
    await waitLoadBalancerReady(page, lbName);
  });
  await step(2, 3, 'Prometheus 리스너 생성', async () => {
    const listenerName = await createPrometheusListener(page, testInfo, lbName);
    detail({ name: listenerName, protocol: 'PROMETHEUS' });
  });
  // 리스너 추가 뒤 ACTIVE 복귀는 따로 기다리지 않는다. 모니터링 수치가 나올 때까지의 대기로 충분하다.
  await step(3, 3, '모니터링 수치 수집 확인', () => waitForMonitoringMetrics(page, testInfo, lbName));
}
