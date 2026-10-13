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
import { deleteTableRowsByNamespace, getNamespace, runPodTerminalCommand } from '../viola-common/utils';
import {
  clickCatalogCard,
  closeRevisionYamlDialog,
  openRevisionYamlAndRevealImageTag,
} from './s9';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S9. Helm 기반 MariaDB 배포·업그레이드·롤백',
  async ({ page }, testInfo) => {
    test.setTimeout(600_000); 
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-095 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백1] mariabd helm chart 이미지 추가 및 확인',
      async () => {
        await openMenuGroup( page, '기본 설정', );
        await openMenuGroup( page, '클러스터 관리',  );
        await clickMenuItem( page, '이미지 저장소', );

        await searchByKeyword(page, 'viola-managed-registry');
        await clickTableName(page, 'viola-managed-registry');
        await clickTableName(page, 'library');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '095-library');

        await clickMenuItem( page, '이미지 저장소', );
        await searchByKeyword(page, 'viola-managed-registry');
        await clickTableName(page, 'viola-managed-registry');
        await clickTableName(page, 'charts');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '095-helm-charts');
      },
    );

    await runStep(
      'INT-VLA-096 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백2] MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)',
      async () => {
        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '스토리지',  );
        await clickMenuItem( page, '볼륨 관리', );
        await searchByKeyword(page, 'bqa-s9');
        await captureStep(page, testInfo, '096-pvc');

        await clickMenuItem( page, '볼륨 관리', );
        await clickTab(page, '퍼시스턴트 볼륨');
        await searchByKeyword(page, 'bqa-s9');
        await captureStep(page, testInfo, '096-pv');

        await clickMenuItem( page, '볼륨 관리', );
        await clickTab(page, '스토리지 클래스');
        await clickTableName(
          page,
          '*',
          'all',
          async (name, index) => {
            await clickTab(page, '퍼시스턴트 볼륨 클레임');
            await page.waitForTimeout(2_000);
            await captureStep(
              page,
              testInfo,
              `096-csi-storageclass-${index + 1}-${name}`,
            );
          },
        );
      },
    );
        
    await runStep(
      'INT-VLA-097 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백3] mariadb를 위한 Secret 생성',
      async () => {
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '구성 관리', );
        await clickTab(page, '시크릿');

        await searchByKeyword(page, 'auth');
        await clickTableName(page, 'bqa-s9-*-fixed');
        await captureStep( page, testInfo, '097-secret-auth',);
      },
    );

    await runStep(
      'INT-VLA-100 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백6] 배포 확인',
      async () => {
        await clickMenuItem( page, '구성 관리', );  //secret 캡쳐
        await searchByKeyword(page, '-s9');
        await captureStep( page, testInfo, '100-secret',);

        await clickTab( page, '컨피그맵', );  //configmap 캡쳐
        await searchByKeyword(page, '-s9');
        await captureStep( page, testInfo, '100-configmap',);

        await openMenuGroup( page, '네트워크',  ); //service 캡쳐
        await clickMenuItem( page, '서비스', ); 
        await searchByKeyword(page, '-s9');
        await clickTableName(
          page,
          'bqa-s9-*',
          'all',
          async (name, index) => {
            await page.waitForTimeout(2_000);
            await captureStep(
              page,
              testInfo,
              `100-service-${index + 1}`,
            );
          },
          getNamespace(),
        );

        await openMenuGroup( page, '워크로드',  ); //statefulset 캡쳐
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '스테이트풀셋');
        await searchByKeyword(page, '-s9');
        await clickTableName(page, 'bqa-s9-*');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '100-statefulset',);
      },
    );

    await runStep(
      'INT-VLA-101 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백7] db 생성',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '파드');

        await searchByKeyword(page, '-s9');
        await deleteTableRowsByNamespace(page, { name: 'bqa-s9-*-mariadb-0' });
        await page.waitForTimeout(30_000); //pod 삭제 후 대기

        await page.reload();
        await searchByKeyword(page, '-s9');
        await page.waitForTimeout(20_000);
        await clickTableName(page, 'bqa-s9-*-mariadb-0');

        await runPodTerminalCommand(
          page,
          '/opt/bitnami/mariadb/bin/mariadb -uroot -pCloud1234',
          undefined,
          {
            retryUntil: /MariaDB \[/,
            timeout: 180_000,
          },
        );
        await runPodTerminalCommand(page, 'use bqa_test_db;');
        await runPodTerminalCommand(page, 'select * from customers;');

        await captureStep( page, testInfo, '101-db-create',);
      },
    );

    await runStep(
      'INT-VLA-105 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백11] db data 확인',
      async () => {
        await captureStep( page, testInfo, '105-db-data-check',);
      },
    );

    await runStep(
      'INT-VLA-103 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백9] db 추가',
      async () => {
        await clickMenuItem( page, '작업 관리', );
        await searchByKeyword(page, '-s9');
        await clickTableName(page, 'bqa-s9-*');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '103-job',);
      },
    );

    await runStep(
      'INT-VLA-098 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백4] 카탈로그 생성',
      async () => {
        await openMenuGroup( page, '서비스 카탈로그',  );
        await clickMenuItem( page, '카탈로그 관리', );
        await clickTab(page, '카탈로그 허브');

        await searchByKeyword(page, '-s9');
        await clickCatalogCard(page, 'bqa-s9-*');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '098-catalog',);
      },
    );
    
    await runStep(
      'INT-VLA-099 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백5] 카탈로그 설치',
      async () => {
        await clickMenuItem( page, '카탈로그 관리', );
        await clickTab(page, '설치 목록');

        await searchByKeyword(page, '-s9');
        await clickTableName(page, 'bqa-s9-*');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '099-catalog-install',);
      },
    );

    await runStep(
      'INT-VLA-102 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백8] 배포 수정 - 이미지 버전 업데이트',
      async () => {
        await clickTab(page, '수정 이력');
        await openRevisionYamlAndRevealImageTag(page, 2);

        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '102-deployment-update',);
        await closeRevisionYamlDialog(page);
      },
    );

    await runStep(
      'INT-VLA-104 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백10] 배포 수정 - 이전버전으로 이미지 버전 롤백',
      async () => {
        await clickMenuItem(page, '카탈로그 관리');
        await clickTab(page, '설치 목록');
        await searchByKeyword(page, '-s9');
        await clickTableName(page, 'bqa-s9-*');

        await clickTab(page, '수정 이력');
        await openRevisionYamlAndRevealImageTag(page, 3);
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '104-deployment-rollback',);
        await closeRevisionYamlDialog(page);
      },
    );
  },
);

