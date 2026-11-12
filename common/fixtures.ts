import {
  test as base,
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  ensureProduct,
  productFromTestFile,
} from './utils/actions';

import {
  isViolaResourceDeleteTest,
} from './reporting/paths';
import {
  resetScenarioSteps,
  saveScenarioStepsXlsx,
} from './reporting/scenario-steps';
import {
  end_log,
  init_log,
  violaScenarioFromTestFile,
} from './logging/test-log';
import { flushScenarioVideos, saveScenarioVideo } from './utils/screenshot';

/** page fixture setup: 최초 1회 + 실패 시 1회 재시도 */
const VIOLA_PAGE_SETUP_ATTEMPTS = 2;

async function prepareViolaPage(
  page: Page,
  startPath: string,
  product: string | undefined,
) {
  await page.goto('/');

  // 사이드바 메뉴가 그려진 뒤에 제품 전환과 시나리오를 시작합니다.
  await expect(
    page.getByRole('menuitem').first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  if (product) {
    await ensureProduct(page, product);
  }

  if (startPath !== '/') {
    await page.goto(startPath);

    await expect(
      page.getByRole('menuitem').first(),
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
  }
}

//시나리오 스펙에서 사용하는 공용 test 객체
type ScenarioOptions = {
   //시나리오가 시작할 경로 설정
  startPath: string;
};

type ScenarioFixtures = {
  scenarioStepsReport: void;
  violaLog: Awaited<ReturnType<typeof init_log>> | undefined;
};

type ScenarioWorkerFixtures = {
  flushVideos: void;
};

export const test = base.extend<
  ScenarioOptions & ScenarioFixtures,
  ScenarioWorkerFixtures
>({
  flushVideos: [async ({}, use) => {
    await use();
    await flushScenarioVideos();
  }, { scope: 'worker', auto: true }],

  startPath: [
    '/',
    {
      option: true,
    },
  ],

  /*
   * run.mjs 실행 시에는 PW_LOG_FILE로 중복을 막고,
   * npx playwright test 직접 실행 시 Viola 로그 fallback을 제공합니다.
   */
  /*
   * page setup 실패(제품 전환·타임아웃 등)여도 teardown에서 xlsx를 남깁니다.
   * runStep 계획 대비 미실행 TC는 BLOCK으로 채웁니다.
   */
  scenarioStepsReport: [
    async ({}, use, testInfo) => {
      resetScenarioSteps(testInfo);

      await use(undefined);

      if (!isViolaResourceDeleteTest(testInfo.file)) {
        await saveScenarioStepsXlsx(testInfo);
      }
    },
    {
      auto: true,
    },
  ],

  violaLog: [
    async ({}, use, testInfo) => {
      const scenario = violaScenarioFromTestFile(
        testInfo.file,
      );

      if (
        productFromTestFile(testInfo.file) !== 'viola'
        || !scenario
      ) {
        await use(undefined);
        return;
      }

      const handle = await init_log({
        logDir: `log/viola/${scenario}`,
        scenario,
      });

      await use(handle);
      await end_log(handle);
    },
    {
      auto: true,
    },
  ],

  page: async (
    { page, startPath },
    use,
    testInfo,
  ) => {
    const product = productFromTestFile(
      testInfo.file,
    );
    let setupError: unknown;

    for (
      let attempt = 1;
      attempt <= VIOLA_PAGE_SETUP_ATTEMPTS;
      attempt += 1
    ) {
      try {
        await prepareViolaPage(
          page,
          startPath,
          product,
        );
        setupError = undefined;
        break;
      } catch (error) {
        setupError = error;

        if (attempt >= VIOLA_PAGE_SETUP_ATTEMPTS) {
          break;
        }

        console.warn(
          `[Viola] page setup 재시도 (${attempt + 1}/${VIOLA_PAGE_SETUP_ATTEMPTS})`,
        );
      }
    }

    if (setupError) {
      throw setupError;
    }

    await use(page);

    if (!isViolaResourceDeleteTest(testInfo.file)) {
      await saveScenarioVideo(
        page,
        testInfo.file,
      );
    }
  },
});

export { expect };
