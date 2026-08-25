import {
  test as base,
  expect,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  ensureProduct,
  productFromTestFile,
} from './utils/actions';

import { saveScenarioStepsXlsx } from './report/save-scenario-steps';
import { saveScenarioVideo } from './utils/screenshot';

//시나리오 스펙에서 사용하는 공용 test 객체
type ScenarioOptions = {
   //시나리오가 시작할 경로 설정
  startPath: string;
};

export const test = base.extend<ScenarioOptions>({
  startPath: [
    '/',
    {
      option: true,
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

    await use(page);

    await saveScenarioVideo(
      page,
      testInfo.file,
    );
    await saveScenarioStepsXlsx(testInfo);
  },
});

export { expect };
