import {
  test,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  clickTableName,
  createResourceFromYaml,
  deleteTableRowsByNamespace,
  ensureViolaCluster,
  getNamespace,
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
  getServiceClusterIp,
  saveServiceClusterIp,
  setIstioInjection,
} from './s6';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S06. 서비스 메시 구성',
  async ({ page }, testInfo) => {
    test.setTimeout(1_800_000);
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-082 | Service-Mesh Pre-Setting 1 - Namespace에 ISTIO 비활성화 > 활성화로 변경',
      async () => {
        await step(1, 2, 'Istio 활성화', async () => {
          await openCatalogScreen(page, 'Namespace');
          await searchByKeyword(page, getNamespace());
          await clickTableName(page, getNamespace());
          await setIstioInjection(page, '활성화');
        });
        await step(2, 2, 'Istio 활성화 확인', async () => {
          await captureStep(page, testInfo, '82-namespace-istio-enable');
        });
      },
    );

    await runStep(
      'INT-VLA-083 | Service-Mesh Pre-Setting 2 - Configmap 생성',
      async () => {
        await step(1, 2, 'ConfigMap 1 생성 및 확인', async () => {
          await openCatalogScreen(page, 'ConfigMap');
          await createResourceFromYaml(page, 's06/configmap1.yaml');
          await page.waitForTimeout(3_000);
          await searchByKeyword(page, getYamlVar('s06', 'CONFIG_1_NAME'));
          await clickTableName(page, getYamlVar('s06', 'CONFIG_1_NAME'));
          await page.waitForTimeout(2_000);
          //await captureStep(page, testInfo, '83-configmap-v1');
        });
        await step(2, 2, 'ConfigMap 2 생성 및 확인', async () => {
          await openCatalogScreen(page, 'ConfigMap');
          await createResourceFromYaml(page, 's06/configmap2.yaml');
          await page.waitForTimeout(3_000);
          await searchByKeyword(page, getYamlVar('s06', 'CONFIG_2_NAME'));
          await clickTableName(page, getYamlVar('s06', 'CONFIG_2_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '83-configmap-v2');
        });
      },
    );

    await runStep(
      'INT-VLA-084 | Service Mesh - Deployment 생성',
      async () => {
        await step(1, 2, 'Deployment 1 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's06/deployment1.yaml');
          await page.waitForTimeout(5_000);
          await searchByKeyword(page, getYamlVar('s06', 'DEPLOYMENT_1_NAME'));
          await clickTableName(page, getYamlVar('s06', 'DEPLOYMENT_1_NAME'));
          await page.waitForTimeout(2_000);
          //await captureStep(page, testInfo, '84-deployment-v1');
        });
        await step(2, 2, 'Deployment 2 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's06/deployment2.yaml');
          await page.waitForTimeout(5_000);
          await searchByKeyword(page, getYamlVar('s06', 'DEPLOYMENT_2_NAME'));
          await clickTableName(page, getYamlVar('s06', 'DEPLOYMENT_2_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '84-deployment-v2');
        });
      },
    );

    await runStep(
      'INT-VLA-085 | Service Mesh - Service 생성',
      async () => {
        await step(1, 2, 'Service 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Service');
          await createResourceFromYaml(page, 's06/service.yaml');
          await page.waitForTimeout(3_000);
          await searchByKeyword(page, getYamlVar('s06', 'SERVICE_NAME'));
          await clickTableName(page, getYamlVar('s06', 'SERVICE_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '85-service');
        });
        await step(2, 2, 'istio Gateway IP 확인', async () => {
          // service-mesh 검증을 위한 istio-gateway 서비스 ip 확인 (istio-system)
          await openCatalogScreen(page, 'Service');
          await searchByKeyword(page, 'istio-gateway');
          await page.waitForTimeout(2_000);
          await clickTableName(page, 'istio-gateway', 'first', undefined, 'istio-system');
          await saveServiceClusterIp(page, 'istio-gateway');
          console.log(' ');
        });
      },
    );

    await runStep(
      'INT-VLA-086 | Service Mesh - 게이트웨이 생성',
      async () => {
        await step(1, 2, '게이트웨이 생성', async () => {
          await openCatalogScreen(page, 'Gateway');
          await createResourceFromYaml(page, 's06/gateway.yaml', { directYaml: true,});
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, '게이트웨이 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s06', 'GATEWAY_NAME'));
          await clickTableName(page, getYamlVar('s06', 'GATEWAY_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '86-gateway');
        });
      },
    );

    await runStep(
      'INT-VLA-087 | Service Mesh - 가상서비스 생성',
      async () => {
        await step(1, 2, '가상서비스 생성', async () => {
          await openCatalogScreen(page, 'VirtualService');
          await createResourceFromYaml(page, 's06/virtualservice.yaml', {
            directYaml: true,
          });
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, '가상서비스 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s06', 'VIRTUAL_SERVICE_NAME'));
          await clickTableName(page, getYamlVar('s06', 'VIRTUAL_SERVICE_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '87-virtual-service');
        });
      },
    );

    await runStep(
      'INT-VLA-088 | Service Mesh - 트래픽 정책 생성',
      async () => {
        await step(1, 2, '트래픽 정책 생성', async () => {
          await openCatalogScreen(page, 'DestinationRule');
          await createResourceFromYaml(page, 's06/destinationrule.yaml', {
            directYaml: true,
          });
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, '트래픽 정책 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s06', 'DESTINATION_RULE_NAME'));
          await clickTableName(page, getYamlVar('s06', 'DESTINATION_RULE_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '88-traffic-policy');
        });
      },
    );

    await runStep(
      'INT-VLA-089 | Service Mesh 확인',
      async () => {
        await step(1, 2, 'istiod pod 재시작', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, 'istiod'); // istiod 파드 재시작
          await deleteTableRowsByNamespace(page, { namespace: 'istio-system', name: 'istiod-*',});
          console.log('\n  >> Service Mesh 확인을 위해 istiod pod 재시작 대기중...\n');
          await page.waitForTimeout(40_000);
          await page.reload();
        });
        await step(2, 2, 'Service Mesh 통신 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s06', 'DEPLOYMENT_2_NAME')); //DEPLOYMENT_2_NAME or DEPLOYMENT_1_NAME 이든 상관 없음..
          await clickTableName(page, `${getYamlVar('s06', 'DEPLOYMENT_2_NAME')}-*`);
          for (let index = 0; index < 10; index += 1) {
            await runPodTerminalCommand(
              page, `curl -k http://${getServiceClusterIp('istio-gateway')}:80`,
              /Hello/, { retry: true },  );
          }
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '89-service-mesh-check');
        });
      },
    );

    await runStep(
      '-  | Namespace에 ISTIO 활성화 > 비활성화 변경',
      async () => {
        await openCatalogScreen(page, 'Namespace');
        await searchByKeyword(page, getNamespace());
        await clickTableName(page, getNamespace());
        await setIstioInjection(page, '비활성화');
      },
    );
  },
);
