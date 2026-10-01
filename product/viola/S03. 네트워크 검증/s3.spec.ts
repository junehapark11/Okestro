import {
  test,
} from '../../../common/fixtures';

import { ensureViolaCluster } from '../viola-common/utils';

import {
  captureStep,
  clickMenuItem,
  clickTab,
  clickTableName,
  searchByKeyword,
  openMenuGroup,
  runStep,
} from '../../../common/utils/actions';

import {
  runPodTerminalCommand,
  scrollPodTerminalToTop,
} from '../viola-common/utils';

import {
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
    test.setTimeout(420_000); // 시나리오 수행 시 소요되는 시간 설정
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-031 | Nginx Deployment 생성',
      async () => {
        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '디플로이먼트', );

        await searchByKeyword(page, '-deploy');
        await clickTableName(  page, 'bqa-s3-*-1', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await captureStep( page, testInfo, '31-deploy1',);

        await clickMenuItem( page, '컨테이너 관리', );
        await searchByKeyword(page, '-deploy');
        await clickTableName(  page, 'bqa-s3-*-2', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await captureStep( page, testInfo, '31-deploy2',);
      },
    );

    await runStep(
      'INT-VLA-032 | Nginx Service type을 Nodeport로 생성',
      async () => {
        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '네트워크',  );
        await clickMenuItem( page, '서비스', );

        await searchByKeyword(page, '-svc');
        await clickTableName(  page, 'bqa-s3-*-svc-1', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await saveServiceNodePort(page, 'bqa-s3-*-svc-1');  //서비스의 nodeport 확인 및 저장

        await captureStep( page, testInfo, '32-svc1',);

        await clickMenuItem( page, '서비스', );
        await searchByKeyword(page, '-svc');
        await clickTableName(  page, 'bqa-s3-*-svc-2', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await saveServiceNodePort(page, 'bqa-s3-*-svc-2');  //서비스의 nodeport 확인 및 저장

        await captureStep( page, testInfo, '32-svc2',);
      },
    );

    await runStep(
      'INT-VLA-039 | Network Policy test를 위한 Deploy, Network 추가 생성',
      async () => {
        await clickMenuItem( page, '서비스', );
        await searchByKeyword(page, '-svc');
        await clickTableName(  page, 'bqa-s3-*-svc-3', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await saveServiceNodePort(page, 'bqa-s3-*-svc-3');  //서비스의 nodeport 확인 및 저장

        await captureStep( page, testInfo, '39-svc3',);

        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '디플로이먼트', );

        await searchByKeyword(page, '-deploy');
        await clickTableName(  page, 'bqa-s3-*-3', );
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await captureStep( page, testInfo, '39-deploy3',);
      },
    );

    await runStep(
      'INT-VLA-034 | Nodeport 적용 테스트 - Nodeport 통신확인',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );
        await searchByKeyword(page, 'bqa-s3');
        await savePodNode(page);  //pod가 running 되고 있는 node 이름 확인

        await openMenuGroup( page, '기본 설정', );
        await openMenuGroup( page, '클러스터 관리', );
        await clickMenuItem( page, '노드 관리', );
        await searchByKeyword(page, getPodNode());  //node의 ip 주소 확인
        await saveNodeInstanceAddress(page);  //node의 ip 주소 저장

        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );

        await searchByKeyword(page, '-deploy');
        await clickTableName(  page, 'bqa-s3-*-1-*', );
        await page.waitForTimeout(2_000);
        await savePodIp(page, 'bqa-s3-*-1');  //pod1의 ip 주소 저장

        await runPodTerminalCommand(  //pod1에서 nodeport 확인 테스트
          page,
          `curl -v http://${getNodeInstanceAddress()}:${getServiceNodePort('bqa-s3-*-svc-1')}`,
        );
        await scrollPodTerminalToTop(page);

        await captureStep( page, testInfo, '34-nodeport-test',);
      },
    );

    await runStep(
      'INT-VLA-035 | Ingress https 접근을 위한 Secret TLS 생성',
      async () => {
        await clickMenuItem( page, '구성 관리', );
        await clickTab( page, '시크릿', );
        
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-tls-secret', );
        await clickTab(page, 'YAML');

        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await captureStep( page, testInfo, '35-secret',);
      },
    );

    await runStep(
      'INT-VLA-036 | Ingress 리소스 에 Secret 작성 및 생성',
      async () => {
        await openMenuGroup( page, '네트워크',  );
        await clickMenuItem( page, '인그레스', );
        
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-ingress', );

        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await saveIngressHost(page);
        await captureStep( page, testInfo, '36-ingress',);
      },
    );

    await runStep(
      'INT-VLA-040 | NetworkPolicy 생성 - Ingress 생성',
      async () => {
        await clickMenuItem( page, '네트워크 폴리시', );
        
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-ingress', );

        await clickTab(page, 'YAML');
        await page.waitForTimeout(2_000);  //페이지 로딩 대기

        await captureStep( page, testInfo, '40-ingress',);
      },
    );

    await runStep(
      'INT-VLA-041 | NetworkPolicy 생성 - Egress 생성',
      async () => {
        await clickMenuItem( page, '네트워크 폴리시', );
        
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-egress', );
        
        await clickTab(page, 'YAML');
        await page.waitForTimeout(2_000);  //페이지 로딩 대기
        await captureStep( page, testInfo, '41-egress',);
      },
    );

    await runStep(
      'INT-VLA-037 | 적용된 Ingress 테스트를 위한 curl 명령 실행 1',
      async () => {
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );

        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-2-*', );
        await page.waitForTimeout(2_000);
        await savePodIp(page, 'bqa-s3-*-2');  //pod2의 ip 주소 저장

        await runPodTerminalCommand(
          page,
          `grep -q '${getIngressHost()}' /etc/hosts || echo "${getNodeInstanceAddress()} ${getIngressHost()}" >> /etc/hosts; cat /etc/hosts`,
          undefined,
          {
            retryUntil: `${getNodeInstanceAddress()} ${getIngressHost()}`,
          },
        );
        
        await runPodTerminalCommand(  //pod2에서 ingress 확인 테스트
          page,
          `curl -k http://${getIngressHost()}:${getServiceNodePort('bqa-s3-*-svc-2')}`,
        );
        await scrollPodTerminalToTop(page);
        await captureStep( page, testInfo, '37-ingress-test-1',);
      },
    );

    await runStep(
      'INT-VLA-042 | 검증용 curl 파드 생성하여 네트워크 정책 검증 1',
      async () => {  //pod3에서 네트워크 정책 검증
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );

        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-3-*', );
        await page.waitForTimeout(2_000);
        await savePodIp(page, 'bqa-s3-*-3');  //pod3의 ip 주소 저장
        
        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-1')}`, ); //pod3 -> pod1 통신 확인 : NGINX ui 소스 확인됨
        await scrollPodTerminalToTop(page);
        await captureStep( page, testInfo, '42-pod3-network-policy-test-1',);

        await runPodTerminalCommand( page, `clear`, ); 

        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-2')}`, ); //pod3 -> pod2 통신 확인 : NGINX ui 소스 확인됨
        await scrollPodTerminalToTop(page);
        await captureStep( page, testInfo, '42-pod3-network-policy-test-2',);
      },
    );

    await runStep(
      'INT-VLA-043 | 검증용 curl 파드 생성하여 네트워크 정책 검증 2',
      async () => {  //pod1에서 네트워크 정책 검증
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-1-*', );

        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-3')}`, ); //pod1 -> pod3 통신 확인: 통신 안되야 정상임
        await page.waitForTimeout(5_000);
        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-2')}`, ); //pod1 -> pod2 통신 확인 : NGINX ui 소스 확인됨

        await scrollPodTerminalToTop(page);
        await captureStep( page, testInfo, '43-pod1-network-policy-test',);
      },
    );

    await runStep(
      'INT-VLA-044 | 검증용 curl 파드 생성하여 네트워크 정책 검증 3',
      async () => {  //pod2에서 네트워크 정책 검증
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab( page, '파드', );
        await searchByKeyword(page, 'bqa-s3');
        await clickTableName(  page, 'bqa-s3-*-2-*', );
        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-1')}`, ); //pod2 -> pod1 통신 확인 : 통신 안되야 정상임
        await page.waitForTimeout(5_000);
        await runPodTerminalCommand( page, `curl --connect-timeout 5 --max-time 10 -k http://${getPodIp('bqa-s3-*-3')}`, ); //pod2 -> pod3 통신 확인 : NGINX ui 소스 확인됨
        await scrollPodTerminalToTop(page);
        await captureStep( page, testInfo, '44-pod2-network-policy-test',);
      },
    );

  },
);
