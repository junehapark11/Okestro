import { expect, type BrowserContext, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/log/contrabass-run-log';
import { captureStep, clickMenuItem } from '../../../../common/utils/actions';
import { TEST_ENV } from '../../support/env';
import { ALL_PROJECTS, switchContrabassProject } from '../../support/project';
import { waitForContrabassReady } from '../../ui/screen';

const GRAFANA_LOAD_TIMEOUT_MS = 90_000;
/** 「상세 보기」 클릭 후 Grafana 탭·창이 Playwright에 붙을 때까지 기다린다. */
const GRAFANA_POPUP_TIMEOUT_MS = 60_000;
/** 그래프 패널이 데이터를 그릴 시간을 준다. */
const GRAFANA_RENDER_WAIT_MS = 5_000;

async function pollForNewBrowserPage(
  context: BrowserContext,
  pagesBefore: Set<Page>,
  timeoutMs: number,
): Promise<Page | undefined> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    for (const candidate of context.pages()) {
      if (pagesBefore.has(candidate)) continue;
      await candidate.waitForLoadState('domcontentloaded', { timeout: 2_000 }).catch(() => undefined);
      return candidate;
    }
    await new Promise(resolve => setTimeout(resolve, 300));
  }
  return undefined;
}

/** 상세 보기 클릭으로 Grafana가 연다. 별도 Chrome 창은 `page` 이벤트 없이 context.pages()에만 붙는 경우가 있다. */
async function openGrafanaFromDetailButton(
  page: Page,
  context: BrowserContext,
  detailButton: Locator,
): Promise<Page> {
  const pagesBefore = new Set(context.pages());
  const popupPromise = page.waitForEvent('popup', { timeout: GRAFANA_POPUP_TIMEOUT_MS }).catch(() => undefined);
  const pagePromise = context.waitForEvent('page', { timeout: GRAFANA_POPUP_TIMEOUT_MS }).catch(() => undefined);
  const pollPromise = pollForNewBrowserPage(context, pagesBefore, GRAFANA_POPUP_TIMEOUT_MS);
  await detailButton.click();
  const grafanaPage = (await popupPromise) ?? (await pagePromise) ?? (await pollPromise);
  if (!grafanaPage) {
    throw new Error(
      '「상세 보기」 클릭 후 Grafana 창을 Playwright가 찾지 못했습니다. '
      + '화면에 Grafana가 보여도 자동화용 브라우저 컨텍스트에 새 탭·창 이벤트가 오지 않았을 수 있습니다.',
    );
  }
  await grafanaPage.waitForLoadState('domcontentloaded').catch(() => undefined);
  return grafanaPage;
}

/**
 * INT-CON-003 대시보드 그라파나 연동 확인.
 * 상단 프로젝트를 "전체 프로젝트"로 바꾸면 대시보드에 "노드별 가상 자원 개요"(호스트 선택 + 상세 보기)가 나온다.
 * "상세 보기"를 누르면 새 탭에 Grafana "Node Resource Monitoring"이 열리고, 그 화면을 캡처한다.
 * 조회만 하고, 끝나면 상단 프로젝트를 TEST_PROJECT_NAME으로 되돌린다.
 */
export async function verifyDashboardGrafanaLink(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  try {
    await step(1, 3, '전체 프로젝트 대시보드 진입', async () => {
      await switchContrabassProject(page, ALL_PROJECTS);
      const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
      if (pathname !== '/contrabass/dashboard') await clickMenuItem(page, '대시보드');
      await waitForContrabassReady(page);
      await expect(page.getByText('노드별 가상 자원 개요', { exact: true }).first())
        .toBeVisible({ timeout: 60_000 });
      detail({ project: ALL_PROJECTS });
      await page.waitForTimeout(10_000);
      await captureStep(page, testInfo, 'INT-CON-003-dashboard');
    });

    const grafana = await step(2, 3, '노드별 가상 자원 개요 상세 보기', async () => {
      // 이 영역은 대시보드 아래쪽이라 먼저 화면으로 끌어온다.
      const heading = page.getByText('노드별 가상 자원 개요', { exact: true }).first();
      await heading.evaluate(element => element.scrollIntoView({ block: 'start' }));
      const section = page.locator('div').filter({ has: heading }).filter({
        has: page.getByRole('button', { name: /상세\s*보기/ })
          .or(page.getByRole('link', { name: /상세\s*보기/ })),
      }).last();
      const detailButton = section.getByRole('button', { name: /상세\s*보기/ })
        .or(section.getByRole('link', { name: /상세\s*보기/ }))
        .first();
      // "상세 보기"(그라파나 연동) 버튼은 계정 권한에 따라 안 보인다. 없으면 오래 멈추지 않고 권한 확인 안내와 함께 실패한다.
      const hasButton = await detailButton.waitFor({ state: 'visible', timeout: 15_000 })
        .then(() => true, () => false);
      if (!hasButton) {
        await captureStep(page, testInfo, 'INT-CON-003-no-detail-button');
        throw new Error(
          '대시보드 「노드별 가상 자원 개요」 옆에 "상세 보기"(그라파나 연동) 버튼이 보이지 않습니다. '
          + '이 버튼은 계정 권한에 따라 표시되므로, 테스트 계정에 그라파나(모니터링 상세 보기) 권한이 있는지 확인해 주세요.',
        );
      }
      const hostSelect = section.locator('.ant-select-selection-item').first();
      const host = (await hostSelect.innerText({ timeout: 2_000 }).catch(() => '')).trim();
      const popup = await openGrafanaFromDetailButton(page, context, detailButton);
      detail({ host: host || '(기본)', url: new URL(popup.url()).origin });
      return popup;
    });

    try {
      await step(3, 3, 'Grafana 화면 확인', async () => {
        await grafana.bringToFront();
        await expect(grafana.getByText(/Node Resource Monitoring/i).first())
          .toBeVisible({ timeout: GRAFANA_LOAD_TIMEOUT_MS });
        await expect(grafana.getByText(/Resource Overview/i).first())
          .toBeVisible({ timeout: GRAFANA_LOAD_TIMEOUT_MS });
        await grafana.waitForTimeout(GRAFANA_RENDER_WAIT_MS);
        await grafana.waitForTimeout(10_000);
        await captureStep(grafana, testInfo, 'INT-CON-003-grafana');
      });
    } finally {
      await grafana.close().catch(() => undefined);
      await page.bringToFront().catch(() => undefined);
    }
  } finally {
    await switchContrabassProject(page, TEST_ENV.projectName)
      .catch(error => console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}로 되돌리지 못했습니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`));
  }
}
