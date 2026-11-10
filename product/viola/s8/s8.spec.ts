import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import { ensureViolaCluster } from '../viola-common/utils';

import {
  step,
} from '../../../common/logging/viola-step-log';

import {
  captureStep,
  runStep,
} from '../../../common/utils/actions';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S8. 추가 클러스터 생성 및 검증',
  async ({ page }, testInfo) => {  //신규 클러스터 생성 화면 진입 까지만 캡쳐(증적용)
    test.setTimeout(90_000); 
    await ensureViolaCluster(page);

    await console.log("\n >> 본 시나리오는 신규 클러스터 생성 화면 진입 까지만 캡쳐를 진행합니다.");

    await runStep(
      'INT-VLA-091 | [추가 클러스터 생성 및 동작 확인1]신규 클러스터 생성',
      async () => {
        await step(1, 2, '신규 클러스터 생성 화면 이동', async () => {
          await openCatalogScreen(page, 'ClusterSetting');
        });
        await step(2, 2, '신규 클러스터 생성 화면 확인', async () => {
          await page.getByRole('button', { name: '생성' }).click();
          await page.waitForTimeout(5_000);  //그래프 로딩을 위한 20초 대기
          await captureStep( page, testInfo, '91-cluster-creation', );
        });
      },
    );

  },
);
