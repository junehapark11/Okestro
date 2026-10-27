import {
  test as base,
  expect,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  ensureProduct,
  productFromTestFile,
} from './utils/actions';

import {
  resetScenarioSteps,
  saveScenarioStepsXlsx,
} from './report/scenario-steps';
import {
  end_log,
  init_log,
  violaScenarioFromTestFile,
} from './log/log';
import { flushScenarioVideos, saveScenarioVideo } from './utils/screenshot';

//시나리오 스펙에서 사용하는 공용 test 객체
type ScenarioOptions = {
   //시나리오가 시작할 경로 설정
  startPath: string;
};

type ScenarioFixtures = {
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
    await page.goto('/');

    //사이드바 메뉴가 그려진 뒤에 제품 전환과 시나리오를 시작합니다.
    await expect(
      page.getByRole('menuitem').first(),
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    const product = productFromTestFile(
      testInfo.file,
    );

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

    resetScenarioSteps(testInfo);
    await use(page);

    /*
     * Viola 리소스 삭제는 정리용이라 xlsx/영상 리포트를 남기지 않습니다.
     */
    const isViolaDelete = testInfo.file
      .replaceAll('\\', '/')
      .includes('/product/viola/viola-common/delete/delete.spec.ts');

    if (!isViolaDelete) {
      await saveScenarioVideo(
        page,
        testInfo.file,
      );
      await saveScenarioStepsXlsx(testInfo);
    }
  },
});

export { expect };
