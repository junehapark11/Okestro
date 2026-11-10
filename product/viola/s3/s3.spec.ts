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
  runPodTerminalCommand,
  scrollPodTerminalToTop,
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
  createServiceFromYamlWithPortRetry,
  getIngressHost,
  getNodeInstanceAddress,
  getPodIp,
  getPodNode,
  getServiceNodePort,
  saveIngressHost,
  saveNodeInstanceAddress,
  savePodIp,
  savePodNode,
  saveServiceNodePort,
} from './s3';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S3. 네트워크 검증',
  async ({ page }, testInfo) => {
    test.setTimeout(900_000); // 리소스 생성과 네트워크 확인을 포함한 제한 시간
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-031 | Nginx Deployment 생성',
      async () => {
        await step(1, 2, 'Deployment 1 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's03/deployment1.yaml');
          await page.waitForTimeout(5_000);
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
          await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
          await page.waitForTimeout(2_000);
          //await captureStep(page, testInfo, '31-deploy1');
        });
        await step(2, 2, 'Deployment 2 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's03/deployment2.yaml');
          await page.waitForTimeout(5_000);
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
          await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '31-deploy2');
        });
      },
    );

    await runStep(
      'INT-VLA-032 | Nginx Service type을 Nodeport로 생성',
      async () => {
        await step(1, 2, 'Service 1 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Service');
          await createServiceFromYamlWithPortRetry(page, 's03/service1.yaml');
          await page.waitForTimeout(3_000);
          await searchByKeyword(page, getYamlVar('s03', 'SERVICE_1_NAME'));
          await clickTableName(page, getYamlVar('s03', 'SERVICE_1_NAME'));
          await page.waitForTimeout(2_000);
          await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_1_NAME'));
          await captureStep(page, testInfo, '32-svc1');
        });
        await step(2, 2, 'Service 2 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Service');
          await createServiceFromYamlWithPortRetry(page, 's03/service2.yaml');
          await page.waitForTimeout(3_000);
          await searchByKeyword(page, getYamlVar('s03', 'SERVICE_2_NAME'));
          await clickTableName(page, getYamlVar('s03', 'SERVICE_2_NAME'));
          await page.waitForTimeout(2_000);
          await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_2_NAME'));
          //await captureStep(page, testInfo, '32-svc2');
        });
      },
    );

    await runStep(
      'INT-VLA-034 | Nodeport 적용 테스트 - Nodeport 통신확인',
      async () => {
        await step(1, 2, 'NodePort 통신 확인을 위한 Node ip, port 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
          await savePodNode(page);

          await openCatalogScreen(page, 'Node');
          await searchByKeyword(page, getPodNode());
          await saveNodeInstanceAddress(page);

          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
          await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_1_NAME')}-*`);
          await page.waitForTimeout(2_000);
          await savePodIp(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
        });
        await step(2, 2, 'NodePort 통신 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl -v http://${getNodeInstanceAddress()}:${getServiceNodePort(getYamlVar('s03', 'SERVICE_1_NAME'))}`,
            /Welcome to nginx!/,  { retry: true },
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '34-nodeport-test');
        });
      },
    );

    await runStep(
      'INT-VLA-035 | Ingress https 접근을 위한 Secret TLS 생성',
      async () => {
        await step(1, 2, 'Secret 생성', async () => {
          await openCatalogScreen(page, 'Secret');
          await createResourceFromYaml(page, 's03/secret.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Secret 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s03', 'SECRET_NAME'));
          await clickTableName(page, getYamlVar('s03', 'SECRET_NAME'));
          await clickTab(page, 'YAML');
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '35-secret');
        });
      },
    );

    await runStep(
      'INT-VLA-036 | Ingress 리소스 에 Secret 작성 및 생성',
      async () => {
        await step(1, 2, 'Ingress 생성', async () => {
          await openCatalogScreen(page, 'Ingress');
          await createResourceFromYaml(page, 's03/ingress.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Ingress 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s03', 'INGRESS_NAME'));
          await clickTableName(page, getYamlVar('s03', 'INGRESS_NAME'));
          await page.waitForTimeout(2_000);
          await saveIngressHost(page);
          await captureStep(page, testInfo, '36-ingress');
        });
      },
    );

    await runStep(
      'INT-VLA-037 | 적용된 Ingress 테스트를 위한 curl 명령 실행 1',
      async () => {
        await step(1, 3, 'Pod 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
          await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_2_NAME')}-*`);
          await page.waitForTimeout(2_000);
          await savePodIp(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
          console.log('\n');
        });
        await step(2, 3, 'Ingress 통신을 위한 hosts 등록 확인', async () => {
          await runPodTerminalCommand(
            page,
            `grep -q '${getIngressHost()}' /etc/hosts || echo "${getNodeInstanceAddress()} ${getIngressHost()}" >> /etc/hosts; cat /etc/hosts`,
            /qa-nginx.okestro.com/,
            {
              retryUntil: `${getNodeInstanceAddress()} ${getIngressHost()}`,
            },
          );
        });
        await step(3, 3, 'Ingress 통신 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl -k http://${getIngressHost()}:${getServiceNodePort(getYamlVar('s03', 'SERVICE_2_NAME'))}`,
            /Welcome to nginx!/,
            { retry: true },
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '37-ingress-test-1');
        });
      },
    );

    await runStep(
      'INT-VLA-039 | Network Policy test를 위한 Deploy, Network 추가 생성',
      async () => {
        await step(1, 2, 'Deployment 3 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Deployment');
          await createResourceFromYaml(page, 's03/deployment3.yaml');
          await page.waitForTimeout(5_000);

          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
          await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '39-deploy3');
        });
        await step(2, 2, 'Service 3 생성 및 확인', async () => {
          await openCatalogScreen(page, 'Service');
          await createServiceFromYamlWithPortRetry(page, 's03/service3.yaml');
          await page.waitForTimeout(3_000);

          await searchByKeyword(page, getYamlVar('s03', 'SERVICE_3_NAME'));
          await clickTableName(page, getYamlVar('s03', 'SERVICE_3_NAME'));
          await page.waitForTimeout(2_000);
          await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_3_NAME'));
          //await captureStep(page, testInfo, '39-svc3');
        });
      },
    );

    await runStep(
      'INT-VLA-040 | NetworkPolicy 생성 - Ingress 생성',
      async () => {
        await step(1, 2, 'Ingress 정책 생성', async () => {
          await openCatalogScreen(page, 'NetworkPolicy');
          await createResourceFromYaml(page, 's03/networkpolicy-ingress.yaml', { directYaml: true,  });
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Ingress 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s03', 'NETWORK_POLICY_INGRESS_NAME'));
          await clickTableName(page, getYamlVar('s03', 'NETWORK_POLICY_INGRESS_NAME'));
          await clickTab(page, 'YAML');
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '40-ingress');
        });
      },
    );

    await runStep(
      'INT-VLA-041 | NetworkPolicy 생성 - Egress 생성',
      async () => {
        await step(1, 2, 'Egress 정책 생성', async () => {
          await openCatalogScreen(page, 'NetworkPolicy');
          await createResourceFromYaml(page, 's03/networkpolicy-egress.yaml', { directYaml: true });
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Egress 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s03', 'NETWORK_POLICY_EGRESS_NAME'));
          await clickTableName(page, getYamlVar('s03', 'NETWORK_POLICY_EGRESS_NAME'));
          await clickTab(page, 'YAML');
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '41-egress');
        });
      },
    );

    await runStep(
      'INT-VLA-042 | 검증용 curl 파드 생성하여 네트워크 정책 검증 1',
      async () => {
        await step(1, 3, 'Deployment 3 검증 Pod 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
          await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_3_NAME')}-*`);
          await page.waitForTimeout(2_000);
          await savePodIp(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
        });
        await step(2, 3, 'Deployment 3 -> 1 통신 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_1_NAME'))}`,
            /Welcome to nginx!/, { retry: true },
          );
          await scrollPodTerminalToTop(page);
          //await captureStep(page, testInfo, '42-pod3-network-policy-test-1');
        });
        await step(3, 3, 'Deployment 3 -> 2 통신 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_2_NAME'))}`,
            /Welcome to nginx!/, { retry: true },
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '42-pod3-network-policy-test-2');
        });
      },
    );

    await runStep(
      'INT-VLA-043 | 검증용 curl 파드 생성하여 네트워크 정책 검증 2',
      async () => {
        await step(1, 3, 'Deployment 1 Pod 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
          await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_1_NAME')}-*`);
        });
        await step(2, 3, 'Deployment 1 -> 3 통신 차단 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_3_NAME'))}`,
            /timed out/,  { retry: true },
          );
          await page.waitForTimeout(5_000);
        });
        await step(3, 3, 'Deployment 1 -> 2 통신 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_2_NAME'))}`,
            /Welcome to nginx!/,  { retry: true },
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '43-pod1-network-policy-test');
        });
      },
    );

    await runStep(
      'INT-VLA-044 | 검증용 curl 파드 생성하여 네트워크 정책 검증 3',
      async () => {
        await step(1, 3, 'Deployment 2 Pod 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
          await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_2_NAME')}-*`);
        });
        await step(2, 3, 'Deployment 2 -> 1 통신 차단 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_1_NAME'))}`,
            /timed out/, { retry: true },
          );
          await page.waitForTimeout(5_000);
        });
        await step(3, 3, 'Deployment 2 -> 3 통신 확인', async () => {
          await runPodTerminalCommand(
            page,
            `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_3_NAME'))}`,
            /Welcome to nginx!/, { retry: true },
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '44-pod2-network-policy-test');
        });
      },
    );

    await runStep(
      ' | ',
      async () => {
        await openCatalogScreen(page, 'Ingress');
        await deleteTableRowsByNamespace(page, { name: getYamlVar('s03', 'INGRESS_NAME'),});
      },
    );
  },
);
