import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  clickTab,
  clickTableName,
  createResourceFromYaml,
  deleteTopTableRows,
  ensureViolaCluster,
  getNamespace,
  reloadPage,
  runPodTerminalCommand,
  scrollYamlEditor,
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
  editDeploymentReplicas,
  expectRecommendationProvidedTrue,
  selectDashboardClusterOrScroll,
  selectDashboardNamespace,
} from '../viola-common/s4-s5';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S5. VPA 오토스케일링',
  async ({ page }, testInfo) => {
    test.setTimeout(1_800_000); // 고정 대기 ~12분 + 과부하 3회 터미널 + UI 여유 (30분)

    await ensureViolaCluster(page);

    // --- Deployment 생성 (056 → 067 → 072) ---
    await runStep(
      'INT-VLA-056 | VPA mode 설정 - auto ) Deployment 생성',
      async () => {
        await step(1, 2, 'Deployment 생성(Auto mode)', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's05/deployment-auto.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 2, 'Deployment 생성(Auto mode) 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME'));
          await clickTableName(page, getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '56-deployment-vpa-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-067 | VPA mode 설정 - initial인 VPA와 연결될 Deployment 생성',
      async () => {
        await step(1, 2, 'Deployment 생성(Initial mode)', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's05/deployment-initial.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 2, 'Deployment 생성(Initial mode) 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await clickTableName(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '67-deployment-vpa-initial');
        });
      },
    );

    await runStep(
      'INT-VLA-072 | VPA mode 설정 - Off인 VPA와 연결될 Deployment 생성',
      async () => {
        await step(1, 2, 'Deployment 생성(Off mode)', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's05/deployment-off.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 2, 'Deployment 생성(Off mode) 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await clickTableName(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '72-deployment-vpa-off');
        });
      },
    );

    // --- VPA 생성 (057 → 066 → 071) ---
    await runStep(
      'INT-VLA-057 | VPA mode 설정 - auto ) AutoScaling VPA 리소스 생성',
      async () => {
        await step(1, 2, 'VPA 생성(Auto mode)', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await createResourceFromYaml(page, 's05/vpa-auto.yaml');
          console.log('\n >> Auto mode VPA 활성화를 위해 60초 대기합니다...');
          await page.waitForTimeout(60_000);
        });
        await step(2, 2, 'VPA (Auto mode) 권장값 제공 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'VPA_AUTO_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_AUTO_NAME'));
          await expectRecommendationProvidedTrue(page);
          await captureStep(page, testInfo, '57-vpa-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-066 | VPA mode 설정 - initial',
      async () => {
        await step(1, 2, 'VPA 생성(Initial mode)', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await createResourceFromYaml(page, 's05/vpa-initial.yaml');
          console.log('\n >> Initial mode VPA 활성화를 위해 60초 대기합니다...');
          await page.waitForTimeout(60_000);
        });
        await step(2, 2, 'VPA (Initial mode) 권장값 제공 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'VPA_INITIAL_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_INITIAL_NAME'));
          await expectRecommendationProvidedTrue(page);
          await captureStep(page, testInfo, '66-vpa-initial');
        });
      },
    );

    await runStep(
      'INT-VLA-071 | VPA mode 설정 - Off',
      async () => {
        await step(1, 2, 'VPA 생성(Off mode)', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await createResourceFromYaml(page, 's05/vpa-off.yaml');
          console.log('\n >> Off mode VPA 활성화를 위해 60초 대기합니다...');
          await page.waitForTimeout(60_000);
        });
        await step(2, 2, 'VPA (Off mode) 권장값 제공 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'VPA_OFF_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_OFF_NAME'));
          await expectRecommendationProvidedTrue(page);
          await captureStep(page, testInfo, '71-vpa-off');
        });
      },
    );

    // --- 나머지 TC 오름차순 (058 → 075) ---
    await runStep(
      'INT-VLA-058 | VPA mode 설정 - auto ) 검증용 트래픽 과부화 파드 생성 및 테스트',
      async () => {
        await step(1, 2, 'Pod(VPA Auto mode target) 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME')}-*`);
          await runPodTerminalCommand(page, 'ps -ef', 'ps -ef', { retry: true });
          await page.waitForTimeout(2_000); //명령어 오입력 방지를 위한 2초 대기
        });
        await step(2, 2, '트래픽 과부하 실행', async () => {
          await runPodTerminalCommand(
            page,
            'stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s',
            /dispatching hogs/,  { retry: true },
          );
          await captureStep(page, testInfo, '58-pod-overload-auto');
          console.log('\n  >> stress-ng 3분동안 대기...');
          await page.waitForTimeout(170_000); //stress-ng 3분동안 대기
        });
      },
    );

    await runStep(
      'INT-VLA-059 | VPA mode 설정 - auto ) Pod의 상세 탭에서 매트릭 확인',
      async () => {
        await step(1, 1, 'Pod(VPA Auto mode target) 메트릭 확인', async () => {
          await reloadPage(page);
          await clickTab(page, '메트릭');
          await page.waitForTimeout(5_000); //그래프 로딩을 위한 5초 대기
          await captureStep(page, testInfo, '59-pod-metric-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-060 | VPA mode 설정 - auto ) 대시보드에서 매트릭 모니터링',
      async () => {
        await step(1, 2, '대시보드 화면 이동', async () => {
          await openCatalogScreen(page, 'Dashboard');
          await selectDashboardClusterOrScroll(page);
          await selectDashboardNamespace(page);
        });
        await step(2, 2, '대시보드 메트릭 확인', async () => {
          await page.waitForTimeout(5_000); //그래프 로딩을 위한 5초 대기
          await captureStep(page, testInfo, '60-dashboard-metric-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-061 | VPA mode 설정 - auto ) Namespace의 대시보드에서 매트릭 모니터링',
      async () => {
        await step(1, 2, 'Namespace 화면 이동', async () => {
          await openCatalogScreen(page, 'Namespace');
          await searchByKeyword(page, getNamespace());
          await clickTableName(page, getNamespace());
        });
        await step(2, 2, 'Namespace 메트릭 확인', async () => {
          await page.waitForTimeout(5_000); //그래프 로딩을 위한 5초 대기
          await captureStep(page, testInfo, '61-namespace-metric-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-062 | VPA mode 설정 - auto ) 이벤트 모니터링 확인',
      async () => {
        await step(1, 1, '이벤트 확인', async () => {
          await openCatalogScreen(page, 'Event');
          await searchByKeyword(page, 'bqa-s5');
          await captureStep(page, testInfo, '62-event-monitoring-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-063 | VPA mode 설정 - auto ) VPA recommend 값 확인',
      async () => {
        await step(1, 2, 'VPA (Auto mode) 화면 이동', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await searchByKeyword(page, getYamlVar('s05', 'VPA_AUTO_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_AUTO_NAME'));
        });
        await step(2, 2, 'VPA (Auto mode) 권장값 변경 확인', async () => {
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page); //recommendation.target cpu, mem 확인하기 위한 스크롤
          await captureStep(page, testInfo, '63-vpa-recommend-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-064 | VPA mode 설정 - auto ) Pod 삭제 후, VPA recommand 값 적용 확인',
      async () => {
        await step(1, 2, 'Pod(VPA Auto mode target) 삭제', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME'));
          await deleteTopTableRows(page, 1);
          await page.waitForTimeout(30_000); //pod가 삭제되고 running 되기까지 대기시간
          await reloadPage(page);
        });
        await step(2, 2, 'VPA (Auto mode) 권장값 Pod 적용 확인', async () => {
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_AUTO_NAME')}-*`);
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page, 600); //request.cpu, mem 확인하기 위한 스크롤
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '64-pod-remove-vpa-recommend-auto');
        });
      },
    );

    await runStep(
      'INT-VLA-065 | VPA mode 설정 - auto ) 대시보드의 매트릭 모니터링',
      async () => {
        await step(1, 2, '트래픽 감소 대기(Auto mode)', async () => {
          console.log('\n >> 트래픽 감소 로딩 대기 4분 대기중...');
          await page.waitForTimeout(240_000); // 트래픽이 낮아질때까지 대시보드 로딩 대기
        });
        await step(2, 2, '대시보드 메트릭  감소 확인', async () => {
          await openCatalogScreen(page, 'Dashboard');
          await selectDashboardClusterOrScroll(page);
          await selectDashboardNamespace(page);
          await page.waitForTimeout(5_000); //그래프 로딩을 위한 5초 대기
          await captureStep(page, testInfo, '65-dashboard-metric');
        });
      },
    );

    await runStep(
      'INT-VLA-068 | VPA mode 설정 - initial ) 검증용 트래픽 과부화 파드 생성 및 테스트',
      async () => {
        await step(1, 2, 'Pod(VPA Initial mode target) 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME')}-*`);
          await runPodTerminalCommand(page, 'ps -ef', 'ps -ef', { retry: true });
          await page.waitForTimeout(2_000); //명령어 오입력 방지를 위한 2초 대기
        });
        await step(2, 2, '트래픽 과부하 실행(Initial mode)', async () => {
          await runPodTerminalCommand(
            page,
            'stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s',
            /dispatching hogs/,{ retry: true },
          );
          await captureStep(page, testInfo, '68-pod-overload-initial');
          console.log('\n  >> stress-ng 3분 대기...');
          await page.waitForTimeout(120_000); //stress-ng 2분동안 대기
        });
      },
    );

    await runStep(
      'INT-VLA-069 | VPA mode 설정 - initial) VPA recommend 값 확인',
      async () => {
        await step(1, 2, 'VPA (Initial mode) 화면 이동', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await searchByKeyword(page, getYamlVar('s05', 'VPA_INITIAL_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_INITIAL_NAME'));
        });
        await step(2, 2, 'VPA (Initial mode) 권장값 확인', async () => {
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page); //recommendation.target cpu, mem 확인하기 위한 스크롤
          await captureStep(page, testInfo, '69-vpa-recommend-initial');
        });
      },
    );

    await runStep(
      'INT-VLA-070 | VPA mode 설정 - initial ) 신규 pod에 VPA의 recommand 값이 적용되는지 확인',
      async () => {
        await step(1, 2, 'Deployment(VPA Initial mode target) Replica +1 추가', async () => {
          await openCatalogScreen(page, 'Deployment');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await clickTableName(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await editDeploymentReplicas(page);
          await page.waitForTimeout(10_000);
          await reloadPage(page);
        });
        await step(2, 2, 'VPA (Initial mode) 권장값 신규 Pod 적용 확인', async () => {
          await clickTab(page, '파드');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_INITIAL_NAME')}-*`);
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page, 600); //request.cpu, mem 확인하기 위한 스크롤
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '70-new-pod-vpa-recommend-initial');
        });
      },
    );

    await runStep(
      'INT-VLA-073 | VPA mode 설정 - Off) 검증용 트래픽 과부화 파드 생성 및 테스트',
      async () => {
        await step(1, 2, 'Pod(VPA Off mode target) 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_OFF_NAME')}-*`);
          await runPodTerminalCommand(page, 'ps -ef', 'ps -ef', { retry: true });
          await page.waitForTimeout(2_000); //명령어 오입력 방지를 위한 2초 대기
        });
        await step(2, 2, '트래픽 과부하 실행', async () => {
          await runPodTerminalCommand(
            page,
            'stress-ng --cpu 2 --vm 1 --vm-bytes 600M --timeout 180s',
            /dispatching hogs/, { retry: true },
          );
          await captureStep(page, testInfo, '73-pod-overload-off');
          console.log('\n  >> stress-ng 3분 대기...');
          await page.waitForTimeout(180_000); //stress-ng 3분동안 대기
        });
      },
    );

    await runStep(
      'INT-VLA-074 | VPA mode 설정 - Off) VPA recommend 값 확인',
      async () => {
        await step(1, 2, 'VPA (Off mode) 화면 이동', async () => {
          await openCatalogScreen(page, 'VerticalPodAutoscaler');
          await searchByKeyword(page, getYamlVar('s05', 'VPA_OFF_NAME'));
          await clickTableName(page, getYamlVar('s05', 'VPA_OFF_NAME'));
        });
        await step(2, 2, 'VPA (Off mode) 권장값 확인', async () => {
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page); //recommendation.target cpu, mem 확인하기 위한 스크롤
          await captureStep(page, testInfo, '74-vpa-recommend-off');
        });
      },
    );

    await runStep(
      'INT-VLA-075 | VPA mode 설정 - Off) 신규 Pod에 VPA의 recommand 값이 적용되는지 확인',
      async () => {
        await step(1, 2, 'Deployment(VPA Off mode target) Replica +1 추가', async () => {
          await openCatalogScreen(page, 'Deployment');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await clickTableName(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await editDeploymentReplicas(page);
          await page.waitForTimeout(10_000);
          await reloadPage(page);
        });
        await step(2, 2, 'VPA (Off mode) 권장값 신규 Pod 적용 확인', async () => {
          await clickTab(page, '파드');
          await searchByKeyword(page, getYamlVar('s05', 'DEPLOYMENT_OFF_NAME'));
          await clickTableName(page, `${getYamlVar('s05', 'DEPLOYMENT_OFF_NAME')}-*`);
          await clickTab(page, 'YAML');
          await scrollYamlEditor(page, 520); //request.cpu, mem — 075만 조금 덜 내림
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '75-new-pod-vpa-recommend-off');
        });
      },
    );
  },
);
