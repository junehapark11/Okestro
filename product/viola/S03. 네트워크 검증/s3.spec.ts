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
        await openCatalogScreen(page, 'Deployment');
        await createResourceFromYaml(page, 's03/deployment1.yaml');
        await page.waitForTimeout(5_000);

        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
        await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '31-deploy1');

        await openCatalogScreen(page, 'Deployment');
        await createResourceFromYaml(page, 's03/deployment2.yaml');
        await page.waitForTimeout(5_000);

        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
        await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '31-deploy2');
      },
    );

    await runStep(
      'INT-VLA-032 | Nginx Service type을 Nodeport로 생성',
      async () => {
        await openCatalogScreen(page, 'Service');
        await createServiceFromYamlWithPortRetry(page, 's03/service1.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'SERVICE_1_NAME'));
        await clickTableName(page, getYamlVar('s03', 'SERVICE_1_NAME'));
        await page.waitForTimeout(2_000);
        await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_1_NAME'));
        await captureStep(page, testInfo, '32-svc1');

        await openCatalogScreen(page, 'Service');
        await createServiceFromYamlWithPortRetry(page, 's03/service2.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'SERVICE_2_NAME'));
        await clickTableName(page, getYamlVar('s03', 'SERVICE_2_NAME'));
        await page.waitForTimeout(2_000);
        await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_2_NAME'));
        await captureStep(page, testInfo, '32-svc2');
      },
    );

    await runStep(
      'INT-VLA-034 | Nodeport 적용 테스트 - Nodeport 통신확인',
      async () => {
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

        await runPodTerminalCommand(
          page,
          `curl -v http://${getNodeInstanceAddress()}:${getServiceNodePort(getYamlVar('s03', 'SERVICE_1_NAME'))}`,/Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '34-nodeport-test');
      },
    );

    await runStep(
      'INT-VLA-035 | Ingress https 접근을 위한 Secret TLS 생성',
      async () => {
        await openCatalogScreen(page, 'Secret');
        await createResourceFromYaml(page, 's03/secret.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'SECRET_NAME'));
        await clickTableName(page, getYamlVar('s03', 'SECRET_NAME'));
        await clickTab(page, 'YAML');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '35-secret');
      },
    );

    await runStep(
      'INT-VLA-036 | Ingress 리소스 에 Secret 작성 및 생성',
      async () => {
        await openCatalogScreen(page, 'Ingress');
        await createResourceFromYaml(page, 's03/ingress.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'INGRESS_NAME'));
        await clickTableName(page, getYamlVar('s03', 'INGRESS_NAME'));
        await page.waitForTimeout(2_000);
        await saveIngressHost(page);
        await captureStep(page, testInfo, '36-ingress');
      },
    );

    await runStep(
      'INT-VLA-037 | 적용된 Ingress 테스트를 위한 curl 명령 실행 1',
      async () => {
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
        await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_2_NAME')}-*`);
        await page.waitForTimeout(2_000);
        await savePodIp(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));

        await runPodTerminalCommand(
          page,
          `grep -q '${getIngressHost()}' /etc/hosts || echo "${getNodeInstanceAddress()} ${getIngressHost()}" >> /etc/hosts; cat /etc/hosts`,
          /qa-nginx.okestro.com/,
          {
            retryUntil: `${getNodeInstanceAddress()} ${getIngressHost()}`,
          },
        );

        await runPodTerminalCommand(
          page,
          `curl -k http://${getIngressHost()}:${getServiceNodePort(getYamlVar('s03', 'SERVICE_2_NAME'))}`,
          /Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '37-ingress-test-1');
      },
    );

    await runStep(
      'INT-VLA-039 | Network Policy test를 위한 Deploy, Network 추가 생성',
      async () => {
        await openCatalogScreen(page, 'Deployment');
        await createResourceFromYaml(page, 's03/deployment3.yaml');
        await page.waitForTimeout(5_000);

        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
        await clickTableName(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '39-deploy3');

        await openCatalogScreen(page, 'Service');
        await createServiceFromYamlWithPortRetry(page, 's03/service3.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'SERVICE_3_NAME'));
        await clickTableName(page, getYamlVar('s03', 'SERVICE_3_NAME'));
        await page.waitForTimeout(2_000);
        await saveServiceNodePort(page, getYamlVar('s03', 'SERVICE_3_NAME'));
        await captureStep(page, testInfo, '39-svc3');        
      },
    );

    await runStep(
      'INT-VLA-040 | NetworkPolicy 생성 - Ingress 생성',
      async () => {
        await openCatalogScreen(page, 'NetworkPolicy');
        await createResourceFromYaml(page, 's03/networkpolicy-ingress.yaml', {
          directYaml: true,
        });
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'NETWORK_POLICY_INGRESS_NAME'));
        await clickTableName(page, getYamlVar('s03', 'NETWORK_POLICY_INGRESS_NAME'));
        await clickTab(page, 'YAML');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '40-ingress');
      },
    );

    await runStep(
      'INT-VLA-041 | NetworkPolicy 생성 - Egress 생성',
      async () => {
        await openCatalogScreen(page, 'NetworkPolicy');
        await createResourceFromYaml(page, 's03/networkpolicy-egress.yaml', {
          directYaml: true,
        });
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s03', 'NETWORK_POLICY_EGRESS_NAME'));
        await clickTableName(page, getYamlVar('s03', 'NETWORK_POLICY_EGRESS_NAME'));
        await clickTab(page, 'YAML');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '41-egress');
      },
    );

    await runStep(
      'INT-VLA-042 | 검증용 curl 파드 생성하여 네트워크 정책 검증 1',
      async () => {
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));
        await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_3_NAME')}-*`);
        await page.waitForTimeout(2_000);
        await savePodIp(page, getYamlVar('s03', 'DEPLOYMENT_3_NAME'));

        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_1_NAME'))}`,
          /Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '42-pod3-network-policy-test-1');

        await runPodTerminalCommand(page, 'clear');

        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_2_NAME'))}`,
          /Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '42-pod3-network-policy-test-2');
      },
    );

    await runStep(
      'INT-VLA-043 | 검증용 curl 파드 생성하여 네트워크 정책 검증 2',
      async () => {
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_1_NAME'));
        await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_1_NAME')}-*`);

        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_3_NAME'))}`,
          /Timeout was reached/,{ retry: true },
        );
        await page.waitForTimeout(5_000);
        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_2_NAME'))}`,
          /Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '43-pod1-network-policy-test');
      },
    );

    await runStep(
      'INT-VLA-044 | 검증용 curl 파드 생성하여 네트워크 정책 검증 3',
      async () => {
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s03', 'DEPLOYMENT_2_NAME'));
        await clickTableName(page, `${getYamlVar('s03', 'DEPLOYMENT_2_NAME')}-*`);

        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_1_NAME'))}`,
          /Timeout was reached/,{ retry: true },
        );
        await page.waitForTimeout(5_000);
        await runPodTerminalCommand(
          page,
          `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp(getYamlVar('s03', 'DEPLOYMENT_3_NAME'))}`,
          /Welcome to nginx!/,{ retry: true },
        );
        await scrollPodTerminalToTop(page);
        await captureStep(page, testInfo, '44-pod2-network-policy-test');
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
