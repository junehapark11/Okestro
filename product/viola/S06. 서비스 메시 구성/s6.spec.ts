import {
  test,
} from '../../../common/fixtures';

import {
  clickTab,
  clickTableName,
  ensureViolaCluster,
  searchByKeyword,
} from '../viola-common/utils';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
  runStep,
} from '../../../common/utils/actions';

import {
  getNamespace,
  runPodTerminalCommand,
  deleteTableRowsByNamespace,
} from '../viola-common/utils';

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
        await openMenuGroup( page, '기본 설정', );
        await openMenuGroup( page, '클러스터 관리',  );
        await clickMenuItem( page, '네임스페이스 관리', );

        await searchByKeyword(page, getNamespace());
        await clickTableName(page, getNamespace(), );
        await setIstioInjection(page, '활성화');

        await captureStep( page, testInfo, '82-namespace-istio-enable',);
      },
    );

    await runStep(
      'INT-VLA-083 | Service-Mesh Pre-Setting 2 - Configmap 생성',
      async () => {
        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '구성 관리', );
        await clickTab(page, '컨피그맵');

        await searchByKeyword(page, '-config');
        await clickTableName(page, 'bqa-s6-*-config-v1');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '83-configmap-v1',);

        await clickMenuItem( page, '구성 관리', );
        await searchByKeyword(page, '-config');
        await clickTableName(page, 'bqa-s6-*-config-v2');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '83-configmap-v2',);
      },
    );

    await runStep(
      'INT-VLA-084 | Service Mesh - Deployment 생성',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '디플로이먼트');

        await searchByKeyword(page, '-deploy');
        await clickTableName(page, 'bqa-s6-*-v1');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '84-deployment-v1',);

        await clickMenuItem( page, '컨테이너 관리', );
        await searchByKeyword(page, '-deploy');
        await clickTableName(page, 'bqa-s6-*-v2');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '84-deployment-v2',);
      },
    );

    await runStep(
      'INT-VLA-085 | Service Mesh - Service 생성',
      async () => {
        await openMenuGroup( page, '네트워크',  );
        await clickMenuItem( page, '서비스', );
        
        await searchByKeyword(page, '-svc');
        await clickTableName(page, 'bqa-s6-*-svc');
        await page.waitForTimeout(2_000);

        await captureStep( page, testInfo, '85-service',);

        await clickMenuItem( page, '서비스', );  //service-mesh 검증을 위한 istio-gateway 서비스 ip 확인
        await searchByKeyword(page, 'istio');
        await clickTableName(page, 'istio-gateway');
        await page.waitForTimeout(2_000);
        await saveServiceClusterIp(page, 'istio-gateway');
      },
    );

    await runStep(
      'INT-VLA-086 | Service Mesh - 게이트웨이 생성',
      async () => {
        await clickMenuItem( page, '서비스 메시', );
        
        await searchByKeyword(page, '-gw');
        await clickTableName(page, 'bqa-s6-*-gw');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '86-gateway',);
      },
    );

    await runStep(
      'INT-VLA-087 | Service Mesh - 가상서비스 생성',
      async () => {
        await clickMenuItem( page, '서비스 메시', );
        await clickTab(page, '가상 서비스');
        
        await searchByKeyword(page, '-vs');
        await clickTableName(page, 'bqa-s6-*-vs');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '87-virtual-service',);
      },
    );

    await runStep(
      'INT-VLA-088 | Service Mesh - 트래픽 정책 생성',
      async () => {
        await clickMenuItem( page, '서비스 메시', );
        await clickTab(page, '트래픽 정책');
        
        await searchByKeyword(page, '-dr');
        await clickTableName(page, 'bqa-s6-*-dr');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '88-traffic-policy',);
      },
    );

    await runStep(
      'INT-VLA-089 | Service Mesh 확인',
      async () => {
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '파드');

        await searchByKeyword(page, 'istiod');  //istiod 파드 재시작
        await deleteTableRowsByNamespace(page, { namespace: 'istio-system', name: 'istiod-*', });
        await page.waitForTimeout(10_000);
        await page.reload();

        await clickMenuItem( page, '컨테이너 관리', );
        await searchByKeyword(page, '-deploy');
        await clickTableName(page, 'bqa-s6-*-v2-*');
        for (let index = 0; index < 10; index += 1) {
          await runPodTerminalCommand(
            page,
            `curl -k http://${getServiceClusterIp('istio-gateway')}:80`,
          );
        }
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '89-service-mesh-check-v2',);

        await clickMenuItem( page, '컨테이너 관리', );
        await searchByKeyword(page, '-deploy');
        await clickTableName(page, 'bqa-s6-*-v1-*');
        for (let index = 0; index < 10; index += 1) {
          await runPodTerminalCommand(
            page,
            `curl -k http://${getServiceClusterIp('istio-gateway')}:80`,
          );
        }
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '89-service-mesh-check-v1',);
      },
    );

    await runStep(
      '-  | Namespace에 ISTIO 활성화 > 비활성화 변경',
      async () => {
        await openMenuGroup( page, '기본 설정', );
        await openMenuGroup( page, '클러스터 관리',  );
        await clickMenuItem( page, '네임스페이스 관리', );
        await searchByKeyword(page, getNamespace());
        await clickTableName(page, getNamespace(), );
        await setIstioInjection(page, '비활성화');
        //await captureStep( page, testInfo, 'namespace-istio-disable',);
      },
    );
  },
);

