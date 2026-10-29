import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/log/contrabass-run-log';
import { captureStep, clickMenuItem } from '../../../../common/utils/actions';
import { TEST_ENV } from '../../support/env';
import { ALL_PROJECTS, switchContrabassProject } from '../../support/project';
import { waitForContrabassReady } from '../../ui/screen';

const DASHBOARD_PATH = '/contrabass/dashboard';
const DASHBOARD_LOAD_TIMEOUT_MS = 60_000;
/** 전체 프로젝트(공급자 대시보드)는 "전체 …", 프로젝트 대시보드는 "프로젝트 …"로 나온다. */
const CPU_ALLOCATION_TITLE = /^(?:전체|프로젝트) 가상 CPU 할당량$/;
const MEMORY_ALLOCATION_TITLE = /^(?:전체|프로젝트) 가상 Memory 할당량$/;
/** 하단 캡처 기준 영역(공급자 대시보드는 "전체 물리 자원 개요", 프로젝트 대시보드는 "시스템 정보") */
const LOWER_SECTION_TITLE = /^(?:전체 물리 자원 개요|시스템 정보)$/;

/** 대시보드 지표 카드 로딩(ant-card-loading)과 회색 자리표시(ant-skeleton)가 사라질 때까지 기다린다. */
async function waitForDashboardCardsIdle(page: Page): Promise<void> {
  await expect.poll(async () => (
    await page.locator('.ant-card-loading:visible').count()
    + await page.locator('.ant-skeleton:visible').count()
  ), {
    timeout: DASHBOARD_LOAD_TIMEOUT_MS,
    intervals: [500, 1_000, 2_000],
    message: '대시보드 로딩(카드·자리표시)이 끝나지 않았습니다.',
  }).toBe(0);
}

/**
 * 게이지 값은 데이터가 오기 전 "-"와 "데이터가 없습니다"로 먼저 그려진다.
 * 가상 CPU·Memory 할당량 카드에 % 값이 나올 때까지 기다리고, 끝내 안 나오면 경고만 남긴다.
 */
async function waitForDashboardGaugeValues(page: Page): Promise<void> {
  for (const title of [CPU_ALLOCATION_TITLE, MEMORY_ALLOCATION_TITLE]) {
    const heading = page.getByText(title).filter({ visible: true }).first();
    const card = heading.locator(
      'xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " ant-col ")][1]',
    );
    const loaded = await expect.poll(async () => (
      /\d+(?:\.\d+)?\s*%/.test(await card.innerText().catch(() => ''))
    ), {
      timeout: DASHBOARD_LOAD_TIMEOUT_MS,
      intervals: [1_000, 2_000, 3_000],
    }).toBe(true).then(() => true, () => false);
    if (!loaded) {
      console.log(` >> ${String(title)} 값이 ${DASHBOARD_LOAD_TIMEOUT_MS / 1_000}초 안에 나오지 않았습니다("-"/데이터 없음). 현재 화면 그대로 캡처합니다.`);
    }
  }
}

/**
 * INT-CON-002 CONTRABASS 자원 사용 대시보드 조회.
 * 상단 프로젝트를 "전체 프로젝트"로 바꿔 대시보드(공급자 대시보드) → 가상 자원 개요(전체 가상 CPU/Memory 할당량) 확인 → 캡처.
 * 조회만 하고, 끝나면 상단 프로젝트를 TEST_PROJECT_NAME으로 되돌린다.
 */
export async function verifyResourceDashboard(page: Page, testInfo: TestInfo): Promise<void> {
  try {
    await step(1, 3, '전체 프로젝트 대시보드 진입', async () => {
      await switchContrabassProject(page, ALL_PROJECTS);
      const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
      if (pathname !== DASHBOARD_PATH) {
        await clickMenuItem(page, '대시보드');
      }
      await waitForContrabassReady(page);
      await expect(page).toHaveURL(new RegExp(`${DASHBOARD_PATH}/?$`));
      detail({ project: ALL_PROJECTS });
    });

    await step(2, 3, '자원 사용 영역 확인', async () => {
      await expect(page.getByText(/가상\s*자원\s*개요|Virtual\s*Resource/i).filter({ visible: true }).first())
        .toBeVisible({ timeout: DASHBOARD_LOAD_TIMEOUT_MS });
      await expect(page.getByText(CPU_ALLOCATION_TITLE).filter({ visible: true }).first())
        .toBeVisible({ timeout: DASHBOARD_LOAD_TIMEOUT_MS });
      await expect(page.getByText(MEMORY_ALLOCATION_TITLE).filter({ visible: true }).first())
        .toBeVisible({ timeout: DASHBOARD_LOAD_TIMEOUT_MS });
      await waitForDashboardGaugeValues(page);
      await waitForDashboardCardsIdle(page);
    });

    await step(3, 3, '대시보드 캡처', async () => {
      await captureStep(page, testInfo, 'INT-CON-002-dashboard');
      // 아래쪽 영역은 안쪽 스크롤이라 휠 대신 제목을 화면으로 끌어온다.
      const lower = page.getByText(LOWER_SECTION_TITLE).filter({ visible: true }).first();
      if (await lower.isVisible().catch(() => false)) {
        await lower.evaluate(element => element.scrollIntoView({ block: 'start' }));
        await waitForDashboardCardsIdle(page).catch(() => undefined);
        await page.waitForTimeout(1_000);
        await captureStep(page, testInfo, 'INT-CON-002-dashboard-bottom');
      }
    });
  } finally {
    await switchContrabassProject(page, TEST_ENV.projectName)
      .catch(error => console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}로 되돌리지 못했습니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`));
  }
}
