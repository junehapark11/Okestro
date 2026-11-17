import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  clickTab,
  clickTableName,
  createResourceFromYaml,
  deleteTableRowsByNamespace,
  ensureViolaCluster,
  expectTableNameCount,
  getNamespace,
  namespaceTableRows,
  reloadPage,
  runPodTerminalCommand,
  searchByKeyword,
} from '../viola-common/utils';

import {
  step,
} from '../../../common/logging/viola-step-log';

import {
  captureStep,
  runStep,
} from '../../../common/utils/actions';

import {
  getYamlVar,
} from '../viola-common/yaml/yaml';

import {
  clickTableNameWithCpu,
  createCriticalPoint,
  expectHpaScaleStatusTrue,
  openNotification,
  selectDashboardClusterOrScroll,
  selectDashboardNamespace,
} from '../viola-common/s4-s5';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S4. HPA 오토스케일링',
  async ({ page }, testInfo) => {
    test.setTimeout(1_500_000); // HPA 활성화 2분, 과부하 1분 40초, scale down 8분과 나머지 확인을 포함한 제한 시간
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-045 |  임계치 설정',
      async () => {
        await step(1, 2, '임계치 생성', async () => {
          await openCatalogScreen(page, 'CriticalPoint');
          await createCriticalPoint(page, getYamlVar('s04', 'CRITICAL_POINT_NAME'));
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, '임계치 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s04', 'CRITICAL_POINT_NAME'));
          await captureStep(page, testInfo, '45-critical');
        });
      },
    );

    await runStep(
      'INT-VLA-047 | Deployment 대상 생성',
      async () => {
        await step(1, 2, 'Deployment 생성', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's04/deployment.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 2, 'Deployment 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s04', 'DEPLOYMENT_NAME'));
          await clickTableName(page, getYamlVar('s04', 'DEPLOYMENT_NAME'));
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '47-deployment');
        });
      },
    );

    await runStep(
      'INT-VLA-046 | AutoScaling HPA 리소스 생성',
      async () => {
        await step(1, 2, 'HPA 생성', async () => {
          await openCatalogScreen(page, 'HorizontalPodAutoscaler');
          await createResourceFromYaml(page, 's04/hpa.yaml');
          console.log('\n  >> HPA 활성화를 위해 2분 대기합니다...');
          await page.waitForTimeout(100_000);
        });
        await step(2, 2, 'HPA 활성화 확인', async () => {
          await searchByKeyword(page, getYamlVar('s04', 'HPA_NAME'));
          await clickTableName(page, getYamlVar('s04', 'HPA_NAME'));
          await expectHpaScaleStatusTrue(page);
          await captureStep(page, testInfo, '46-hpa');
        });
      },
    );

    await runStep(
      'INT-VLA-048 | 검증용 트래픽 과부화 파드 생성 및 테스트',
      async () => {
        await step(1, 2, '트래픽 과부하 실행', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s04', 'DEPLOYMENT_NAME'));
          await clickTableName(page, `${getYamlVar('s04', 'DEPLOYMENT_NAME')}-*`);
          await runPodTerminalCommand(page, 'ps -ef', 'ps -ef', { retry: true });
          await runPodTerminalCommand(
            page,
            'stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s',
            /dispatching hogs/, { retry: true },
          );
          console.log('\n  >> stress-ng 3분 대기중...');
          await page.waitForTimeout(100_000);
        });
        await step(2, 2, 'HPA scale up 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await expectTableNameCount(page, `${getYamlVar('s04', 'DEPLOYMENT_NAME')}-*`, 10, 'RUNNING');
          await searchByKeyword(page, getYamlVar('s04', 'DEPLOYMENT_NAME'));
          await captureStep(page, testInfo, '48-hpa-overload-pod');
        });
      },
    );

    await runStep(
      'INT-VLA-049 | 설정한 임계치 도달 시, 알림 동작 확인',
      async () => {
        await step(1, 2, '임계치 알림 대기', async () => {
          console.log('\n  >> 임계치 도달 알림 확인을 위한 1분 대기...');
          await page.waitForTimeout(60_000);  //알림 확인을 위한 1분 대기
          await reloadPage(page);
        });
        await step(2, 2, '임계치 알림 확인', async () => {
          await openNotification(page);
          await captureStep(page, testInfo, '49-notification');
        });
      },
    );

    await runStep(
      'INT-VLA-050 | Pod의 상세 탭에서 메트릭 확인',
      async () => {
        await step(1, 2, 'Pod 화면 이동', async () => {
          await openCatalogScreen(page, 'Pod');
          await page.waitForTimeout(10_000);
          await reloadPage(page);
          await searchByKeyword(page, getYamlVar('s04', 'DEPLOYMENT_NAME'));
          await clickTableNameWithCpu(page, `${getYamlVar('s04', 'DEPLOYMENT_NAME')}-*`);
        });
        await step(2, 2, '메트릭 확인', async () => {
          await clickTab(page, '메트릭');
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '50-pod-metric');
        });
      },
    );

    await runStep(
      'INT-VLA-051 | 대시보드에서 매트릭 모니터링',
      async () => {
        await step(1, 2, '대시보드 화면 이동', async () => {
          await openCatalogScreen(page, 'Dashboard');
          await selectDashboardClusterOrScroll(page);
          await selectDashboardNamespace(page);
        });
        await step(2, 2, '메트릭 확인', async () => {
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '51-dashboard-metric');
        });
      },
    );

    await runStep(
      'INT-VLA-052 | Namespace의 대시보드에서 매트릭 모니터링',
      async () => {
        await step(1, 2, 'Namespace 화면 이동', async () => {
          await openCatalogScreen(page, 'Namespace');
          await searchByKeyword(page, getNamespace());
          await clickTableName(page, getNamespace());
        });
        await step(2, 2, '메트릭 확인', async () => {
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '52-namespace-metric');
        });
      },
    );

    await runStep(
      'INT-VLA-053 | 이벤트 모니터링 확인',
      async () => {
        await step(1, 1, '이벤트 확인', async () => {
          await openCatalogScreen(page, 'Event');
          await searchByKeyword(page, getYamlVar('s04', 'RUN_STAMP'));
          await captureStep(page, testInfo, '53-event-monitoring');
        });
      },
    );

    await runStep(
      'INT-VLA-054 | 검증용 파드 제거 및 확인',
      async () => {
        const deploymentName = getYamlVar('s04', 'DEPLOYMENT_NAME');
        const podName = `${deploymentName}-*`;

        await step(1, 2, 'Pod 감소 대기', async () => {
          await openCatalogScreen(page, 'Pod');
          console.log('\n  -> HPA는 일반적으로 5분 간격으로 scale down을 시도합니다. \n  POD 감소 확인을위해 8분 카운트다운 시작합니다. 3분마다 새로고침하며 개수를 확인합니다.');

          const scaleDownWaitMs = 480_000;
          const reloadEveryMs = 180_000;

          for (let elapsed = 0; elapsed < scaleDownWaitMs; elapsed += reloadEveryMs) {
            await page.waitForTimeout(Math.min(reloadEveryMs, scaleDownWaitMs - elapsed));
            await reloadPage(page);
            await openCatalogScreen(page, 'Pod');
            await searchByKeyword(page, deploymentName);

            const runningCount = await namespaceTableRows(page, getNamespace(), podName)
              .filter({
                hasText: /RUNNING/i,
              })
              .count();

            console.log(
              `  POD RUNNING 개수: ${runningCount} (${Math.min(elapsed + reloadEveryMs, scaleDownWaitMs) / 60_000}분 경과)`,
            );

            if (runningCount >= 1 && runningCount <= 2) {
              break;
            }
          }
        });
        await step(2, 2, 'Pod 개수 감소 확인', async () => {
          await expectTableNameCount(page, podName, [1, 2], 'RUNNING');
          console.log('\n');
          await captureStep(page, testInfo, '54-pod-remove');
        });
      },
    );

    await runStep(
      ' | ',
      async () => {
        await openCatalogScreen(page, 'HorizontalPodAutoscaler');
        await deleteTableRowsByNamespace(page, {name: getYamlVar('s04', 'HPA_NAME')});

        await openCatalogScreen(page, 'Deployment');
        await deleteTableRowsByNamespace(page, {name: getYamlVar('s04', 'DEPLOYMENT_NAME')});

        await openCatalogScreen(page, 'CriticalPoint');
        await deleteTableRowsByNamespace(page, {name: getYamlVar('s04', 'CRITICAL_POINT_NAME'), matchBy: 'text', });
      },
    );
  },
);
