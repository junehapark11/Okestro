import {
  test,
  expect,
} from '../../../common/fixtures';

import {
  UI_TIMEOUT,
  captureStep,
  clickMenuItem,
  searchByKeyword,
  clickTab,
  clickTableName,
  openMenuGroup,
  reloadPage,
  runStep,
} from '../../../common/utils/actions';

import {
  deleteTableRowsByNamespace,
  expectTableNameCount,
  expectVolumeBound,
  openTopPodByNamespace,
  runPodTerminalCommand,
  scrollPodTerminalToTop,
} from '../viola-common/utils';

import {
  createResourceQuota,
  openMinioBucket,
  openMinioFolder,
  openMinioWeb,
} from './s1';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S1. 기본 리소스 생성·배포 및 스케줄 백업/복원',
  async ({ page }, testInfo) => {
    test.setTimeout(420_000); // 시나리오 수행 시 소요되는 시간 설정(해당 부분 없으면 playwright 기본 30초로 설정됨)

    await runStep(
      'INT-VLA-009 | ResourceQuota 생성',
      async () => {
        await openMenuGroup(
          page,
          '기본 설정',
        );
        await openMenuGroup(
          page,
          '클러스터 관리',
        );
        await clickMenuItem(
          page,
          '리소스 쿼터 설정',
        );

        await createResourceQuota(page);
        await page.waitForTimeout(3_000);  

        await searchByKeyword(page, '-quota');
        await clickTableName(page, 'bqa-s1-quota');

        await captureStep(
          page,
          testInfo,
          '09-resource-quota',
        );
      },
    );

    await runStep(
      'INT-VLA-017 | Auto Healing 확인',
      async () => {
        await openMenuGroup(
          page,
          '워크플로우',
        );
        await openMenuGroup(
          page,
          '워크로드',
        );
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );

        await searchByKeyword(page, '-deployment');

        await deleteTableRowsByNamespace(page, {
          name: 'bqa-s1-*-deployment-*',
        });

        await page.waitForTimeout(5_000);  

        await captureStep(
          page,
          testInfo,
          '17-delete-pod',
        );         

        await page.waitForTimeout(30_000);  //pod가 다시 running 상태가 되기까지의 대략적으로 걸리는 시간
        await reloadPage(page);
        await page.waitForTimeout(3_000);  

        await captureStep(
          page,
          testInfo,
          '17-autohealing',
        );
      },
    );

    await runStep(
      'INT-VLA-010 |  Nginx Deployment 에 PV/PVC & ConfigMap, Secret & ServiceAccount 적용 및 배포',
      async () => {
        await clickTab(
          page,
          '디플로이먼트',
        );

        await searchByKeyword(page, '-deployment');

        await clickTableName(
          page,
          'bqa-s1-*-deployment',
        );

        await page.waitForTimeout(3_000);

        await captureStep(
          page,
          testInfo,
          '10-deployment',
        );
      },
    );

    await runStep( 
      'INT-VLA-011 |  Nginx Deployment 에 리소스 쿼터 확인',
      async () => {
        await clickMenuItem(
          page,
          '컨테이너 관리',
        );
        await clickTab(
          page,
          '파드',
        );

        await searchByKeyword(page, '-deployment');

        await expectTableNameCount(page, 'bqa-s1-*-deployment-*',4, 'RUNNING');

        await captureStep(
          page,
          testInfo,
          '11-resource-quota',
        );
      },
    );

    await runStep(
      'INT-VLA-012 |  Nginx Deployment 에 PV/PVC 적용 확인',
      async () => {
        await openTopPodByNamespace(page);
        await runPodTerminalCommand(
          page,
          'cat /tmp/share/senario/test.txt',
        );

        await captureStep(
          page,
          testInfo,
          '12-pvpvc-command',
        );
      },
    );

    await runStep(
      'INT-VLA-013 |  Nginx Deployment 에 Secret, ConfigMap 적용 확인',
      async () => {
        await runPodTerminalCommand(page, 'env', /PATH=/);

        await captureStep(
          page,
          testInfo,
          '13-secret-configmap',
        );
      },
    );

    await runStep(
      'INT-VLA-014 | Service Account 접근 확인',
      async () => {
        await runPodTerminalCommand(
          page,
          'TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)',
        );
        await runPodTerminalCommand(
          page,
          'CACERT=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt',
        );
        await runPodTerminalCommand(
          page,
          'APISERVER=https://${KUBERNETES_SERVICE_HOST}',
        );
        await runPodTerminalCommand(
          page,
          'NAMESPACE=$(cat /var/run/secrets/kubernetes.io/serviceaccount/namespace)',
        );

        await runPodTerminalCommand(page, 'clear');
        await runPodTerminalCommand(
          page,
          'curl -s --cacert $CACERT -H "Authorization: Bearer $TOKEN" "$APISERVER/api/v1/namespaces/$NAMESPACE/pods/$HOSTNAME"',
        );
        await scrollPodTerminalToTop(page);
        await captureStep(
          page,
          testInfo,
          '14-01-auth-commands',
        );

        await runPodTerminalCommand(page, 'clear');
        await runPodTerminalCommand(
          page,
          'curl -s --max-time 5 --cacert $CACERT -H "Authorization: Bearer $TOKEN" "$APISERVER/api/v1/namespaces/$NAMESPACE/pods?watch=true"',
        );
        await scrollPodTerminalToTop(page);
        await captureStep(
          page,
          testInfo,
          '14-02-auth-commands',
        );
      },
    );

    await runStep(
      'INT-VLA-015 | Role, Role Binding 확인(Deployment 조회 권한)',
      async () => {
        await runPodTerminalCommand(page, 'clear');
        await runPodTerminalCommand(
          page,
          'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"  "$APISERVER/apis/apps/v1/namespaces/$NAMESPACE/deployments"',
        );

        await captureStep(
          page,
          testInfo,
          '15-role-role-binding',
        );
      },
    );

    await runStep(
      'INT-VLA-016 | Role, Role Binding 확인(Pod list 권한)',
      async () => {
        await runPodTerminalCommand(page, 'clear');
        await runPodTerminalCommand(
          page,
          'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"  "$APISERVER/apis/apps/v1/namespaces/$NAMESPACE/pods"',
        );
        await scrollPodTerminalToTop(page);
        await captureStep(
          page,
          testInfo,
          '16-role-role-binding',
        );
      },
    );

    await runStep(
      'INT-VLA-021 | Service Account에 Cluster Role, Cluster Role Binding 적용 확인',
      async () => {
        await runPodTerminalCommand(page, 'clear');
        await runPodTerminalCommand(
          page,
          'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"   "$APISERVER/api/v1/namespaces/monitoring/pods"',
        );
        await scrollPodTerminalToTop(page);
        await captureStep(
          page,
          testInfo,
          '21-auth-commands',
        );
      },
    );

    await runStep(
      'INT-VLA-001 |  Configmap 생성 및 환경변수 값 적용',
      async () => {
        await clickMenuItem(
          page,
          '구성 관리',
        );
        await clickTab(
          page,
          '컨피그맵',
        );
        await searchByKeyword(page, '-configmap');
        await clickTableName(page, 'bqa-s1-*-configmap');

        await captureStep(
          page,
          testInfo,
          '01-configmap',
        );
      },
    );

    await runStep(
      'INT-VLA-002 | Secret 생성 및 환경변수 값 적용',
      async () => {
        await clickMenuItem(
          page,
          '구성 관리',
        );
        await clickTab(
          page,
          '시크릿',
        );
        await searchByKeyword(page, '-secret');
        await clickTableName(page, 'bqa-s1-*-secret');

        await captureStep(
          page,
          testInfo,
          '02-secret',
        );
      },
    );

    await runStep(
      'INT-VLA-004 |  Persistent Volume 생성',
      async () => {
        await openMenuGroup(
          page,
          '워크플로우',
        );
        await openMenuGroup(
          page,
          '스토리지',
        );
        await clickMenuItem(
          page,
          '볼륨 관리',
          false,
        );

        await clickTab(
          page,
          '퍼시스턴트 볼륨',
        );

        await searchByKeyword(page, '-pv');
        await clickTableName(page, 'bqa-s1-*-pv');

        await captureStep(
          page,
          testInfo,
          '04-volume',
        );
      },
    );

    await runStep(
      'INT-VLA-003 |  Persistent Volume Claim 생성',
      async () => {
        await clickMenuItem(
          page,
          '볼륨 관리',
          false,
        );
        await clickTab(
          page,
          '퍼시스턴트 볼륨 클레임',
        );

        await searchByKeyword(page, '-pvc');
        await clickTableName(page, 'bqa-s1-*-pvc');

        await captureStep(
          page,
          testInfo,
          '03-pvc',
        );
      },
    );

    await runStep(
      'INT-VLA-005 |  PV/PVC 바인딩 확인',
      async () => {
        await clickMenuItem(
          page,
          '볼륨 관리',
          false,
        );

        await searchByKeyword(page, '-pvc');

        await expectVolumeBound(page, 'bqa-s1-*');

        await captureStep(
          page,
          testInfo,
          '05-persistent-volume-claim-binding',
        );

        await clickTab(
          page,
          '퍼시스턴트 볼륨',
        );

        await searchByKeyword(page, '-pv');

        await expectVolumeBound(page, 'bqa-s1-*');

        await captureStep(
          page,
          testInfo,
          '05-persistent-volume-binding',
        );

      },
    );

    await runStep(
      'INT-VLA-006 | Service Account 생성',
      async () => {
        await openMenuGroup(
          page,
          '기본 설정',
        );
        await openMenuGroup(
          page,
          '보안 및 권한 관리',
        );
        await clickMenuItem(
          page,
          '서비스 어카운트 관리',
        );

        await searchByKeyword(page, '-sa');

        await clickTableName(page, 'bqa-s1-*-sa');

        await captureStep(
          page,
          testInfo,
          '06-service-account',
        );
      },
    );

    await runStep(
      'INT-VLA-007 | Role 생성',
      async () => {
        await clickMenuItem(
          page,
          '롤 관리',
        );

        await searchByKeyword(page, '-role');

        await clickTableName(page, 'bqa-s1-*-role');

        await captureStep(
          page,
          testInfo,
          '07-role',
        );
      },
    );

    await runStep(
      'INT-VLA-008 | RoleBinding 생성',
      async () => {
        await clickMenuItem(
          page,
          '롤 관리',
        );

        await clickTab(
          page,
          '롤 바인딩',
        );

        await searchByKeyword(page, '-rolebinding');

        await clickTableName(page, 'bqa-s1-*-rolebinding');

        await captureStep(
          page,
          testInfo,
          '08-role-binding',
        );
      },
    );

    await runStep(
      'INT-VLA-019 | ClusterRole 생성',
      async () => {
        await clickMenuItem(
          page,
          '클러스터 롤 관리',
        );

        await searchByKeyword(page, '-clusterrole');

        await clickTableName(page, 'bqa-s1-*-clusterrole');

        await captureStep(
          page,
          testInfo,
          '19-cluster-role',
        );
      },
    );

    await runStep(
      'INT-VLA-020 | ClusterRoleBinding 생성',
      async () => {
        await clickMenuItem(
          page,
          '클러스터 롤 관리',
        );
        await clickTab(
          page,
          '클러스터 롤 바인딩',
        );

        await searchByKeyword(page, '-clusterrolebinding');

        await clickTableName(page, 'bqa-s1-*-clusterrolebinding');

        await captureStep(
          page,
          testInfo,
          '20-cluster-role-binding',
        );
      },
    );

    await runStep(
      'INT-VLA-081 | 백업 확인',
      async () => {
        await openMenuGroup(
          page,
          '클러스터 관리',
        );
        await clickMenuItem(
          page,
          '백업',
        );

        await page.waitForTimeout(35_000);

        await searchByKeyword(page, '-schedule');

        await captureStep(
          page,
          testInfo,
          '81-backup',
        );

        const restoreHistoryTab = page
          .getByRole('radio', {
            name: '복원 이력',
            exact: true,
          })
          .first()
          .locator('xpath=ancestor::label[1]');
        await expect(restoreHistoryTab).toBeVisible({
          timeout: UI_TIMEOUT,
        });
        await restoreHistoryTab.click();
        await page.waitForTimeout(20_000);
        await searchByKeyword(page, '-schedule');
        await captureStep(
          page,
          testInfo,
          '81-restore-backup',
        );
      },
    );

    await runStep(
      'INT-VLA-080 | 스케줄 백업 생성',
      async () => {
        const scheduleTab = page
          .getByRole('radio', {
            name: '스케줄',
            exact: true,
          })
          .first()
          .locator('xpath=ancestor::label[1]');

        await expect(scheduleTab).toBeVisible({
          timeout: UI_TIMEOUT,
        });
        await scheduleTab.click();

        await page.waitForTimeout(20_000);

        await searchByKeyword(page, '-schedule');

        await captureStep(
          page,
          testInfo,
          '80-schedule',
        );
      },
    );

    await runStep(
      ' | ',
      async () => {
        await clickMenuItem(
          page,
          '리소스 쿼터 설정',
        );
        await deleteTableRowsByNamespace(page, {
          name: 'bqa-s1-quota',
        });
      },
    );

    await runStep(
      'INT-VLA-124 | MinIO & 솔루션 포탈 정합성 확인',
      async () => {
        const minioPage = await openMinioWeb(page);
        await openMinioBucket(minioPage);

        await openMinioFolder(minioPage, 'backups');
        await captureStep(
          minioPage,
          testInfo,
          '124-minio-backups',
        );

        await openMinioBucket(minioPage);
        await openMinioFolder(minioPage, 'restores');
        await captureStep(
          minioPage,
          testInfo,
          '124-minio-restores',
        );

        await minioPage.close();
      },
    );
  },
);
