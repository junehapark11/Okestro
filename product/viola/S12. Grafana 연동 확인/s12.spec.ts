import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  test,
} from '../../../common/fixtures';

import {
  captureStep,
  clickMenuItem,
  clickTab,
  clickTableName,
  openMenuGroup,
  runStep,
  searchByKeyword,
} from '../../../common/utils/actions';
import { getNamespace } from '../viola-common/utils';

test.use({
  ignoreHTTPSErrors: true,
});

async function openGrafanaAndCapture(
  page: Page,
  testInfo: TestInfo,
  buttonName: RegExp,
  screenshotName: string,
) {
  const popupPromise = page.waitForEvent(
    'popup',
  );

  await page
    .getByRole(
      'button',
      {
        name: buttonName,
      },
    )
    .click();

  const grafanaPage = await popupPromise;

  await grafanaPage.waitForLoadState(
    'domcontentloaded',
  );
  await grafanaPage.waitForTimeout(
    8_000,
  );

  await captureStep(
    grafanaPage,
    testInfo,
    screenshotName,
  );

  await grafanaPage.close();
  await page.bringToFront();
}

test(
  'Viola S12. Grafana 연동 확인',
  async ({ page }, testInfo) => {
    test.setTimeout(120_000);

    await runStep(
      'INT-VLA-121 | [Grafana 연동 확인1] 대시보드 Grafana 연동 확인',
      async () => {
        await openMenuGroup( page, '대시보드', );
        await openGrafanaAndCapture( page, testInfo, /컴포넌트 상세\s*보기/, '121-component-grafana',);
        await page.waitForTimeout(5_000);
        await openGrafanaAndCapture( page, testInfo, /ETCD 상세\s*보기/, '121-etcd-grafana',);
      },
    );

    //await runStep(  //3.0.5에서만 지원
    //  'INT-VLA-122 | [Grafana 연동 확인2] Cilium Grafana 연동 확인',
    //  async () => {
    //    await openMenuGroup( page, '워크플로우', );
    //    await openMenuGroup( page, '워크로드',  );
    //    await clickMenuItem( page, '컨테이너 관리', );
    //    await clickTab(page, '데몬셋');

    //    await searchByKeyword(page, 'cilium');
    //    await clickTableName(page, 'cilium');

    //    await openGrafanaAndCapture( page, testInfo, /상세\s*보기/, '122-daemon-set-grafana',);
    //  },
    //);

    //await runStep(  //3.0.5에서만 지원
    //  'INT-VLA-123 | [Grafana 연동 확인3] Logs Grafana 연동 확인',
    //  async () => {
    //    await openMenuGroup( page, '기본 설정', );
    //    await openMenuGroup( page, '클러스터 관리',  );
    //    await clickMenuItem( page, '네임스페이스 관리', );

    //    await searchByKeyword(page, getNamespace());
    //    await clickTableName(page, getNamespace());

    //    await openGrafanaAndCapture( page, testInfo, /로그\s*보기/, '123-logs-grafana',);
    //  },
    //);
  },
);
