import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  clickTableName,
  ensureViolaCluster,
  getNamespace,
  searchByKeyword,
} from '../viola-common/utils';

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

async function openGrafanaAndCapture(
  page: Page,
  testInfo: TestInfo,
  buttonName: RegExp,
  screenshotName?: string,
) {
  await page.waitForTimeout(5_000);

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

  if (screenshotName) {
    await grafanaPage.waitForTimeout(
      12_000,
    );
    await captureStep(
      grafanaPage,
      testInfo,
      screenshotName,
    );
  } else {
    await grafanaPage.waitForTimeout(
      5_000,
    );
  }

  await grafanaPage.close();
  await page.bringToFront();
}

test(
  'Viola S12. Grafana 연동 확인',
  async ({ page }, testInfo) => {
    test.setTimeout(120_000);
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-121 | [Grafana 연동 확인1] 대시보드 Grafana 연동 확인',
      async () => {
        await step(1, 2, '컴포넌트 Grafana 확인', async () => {
          await openCatalogScreen(page, 'Dashboard');
          await openGrafanaAndCapture( page, testInfo, /컴포넌트 상세\s*보기/, '121-component-grafana',);
        });
        await step(2, 2, 'ETCD Grafana 확인', async () => {
          await openGrafanaAndCapture( page, testInfo, /ETCD 상세\s*보기/, );
          //await openGrafanaAndCapture( page, testInfo, /ETCD 상세\s*보기/, '121-etcd-grafana',);
        });
      },
    );

    await runStep( 
      'INT-VLA-122 | [Grafana 연동 확인2] Cilium Grafana 연동 확인',
      async () => {
        await step(1, 2, 'Cilium DaemonSet 화면 이동', async () => {
          await openCatalogScreen(page, 'DaemonSet');
          await searchByKeyword(page, 'cilium');
          await clickTableName(page, 'cilium');
        });
        await step(2, 2, 'Cilium Grafana 확인', async () => {
          await openGrafanaAndCapture( page, testInfo, /상세\s*보기/, '122-daemon-set-grafana',);
        });
      },
    );

    await runStep(
      'INT-VLA-123 | [Grafana 연동 확인3] Logs Grafana 연동 확인',
      async () => {
        await step(1, 2, 'Namespace 화면 이동', async () => {
          await openCatalogScreen(page, 'Namespace');
          await searchByKeyword(page, getNamespace());
          await clickTableName(page, getNamespace());
        });
        await step(2, 2, '로그 Grafana 확인', async () => {
          await openGrafanaAndCapture( page, testInfo, /로그\s*보기/, '123-logs-grafana',);
        });
      },
    );
  },
);
