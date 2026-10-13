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
import { scrollYamlEditor } from '../viola-common/s4-s5';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S11. CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 완료',
  async ({ page }, testInfo) => {
    test.setTimeout(600_000); 
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-113 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 1] 고객사 CSI StorageClass 설치 확인',
      async () => {
        await openMenuGroup( page, '워크플로우', );
        await openMenuGroup( page, '스토리지',  );
        await clickMenuItem( page, '볼륨 관리', );
        await clickTab(page, '스토리지 클래스');

        await clickTableName(
          page,
          '*',
          'all',
          async (name, index) => {
            await page.waitForTimeout(2_000);
            await captureStep(
              page,
              testInfo,
              `113-csi-storageclass-${index + 1}-${name}`,
            );
          },
        );
      },
    );

    await runStep(
      'INT-VLA-115 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 3] 고객사 CSI StorageClass 생성',
      async () => {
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
              `115-csi-storageclass-${index + 1}`,
            );
          },
        );
      },
    );

    await runStep(
      'INT-VLA-116 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 4] MariaDB Service 생성',
      async () => {
        await openMenuGroup( page, '네트워크',  );
        await clickMenuItem( page, '서비스', );
       
        await searchByKeyword(page, '-s11');
        await clickTableName(
          page,
          'bqa-s11-*',
          'all',
          async (name, index) => {
            await page.waitForTimeout(2_000);
            await captureStep(
              page,
              testInfo,
              `116-service-${index + 1}`,
            );
          },
          getNamespace(),
        );
      },
    );
        
    await runStep(
      'INT-VLA-114 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 2] MariaDB를 위한 Secret 생성',
      async () => {
        await openMenuGroup( page, '워크로드',  );
        await clickMenuItem( page, '구성 관리', );
        await clickTab(page, '시크릿');

        await searchByKeyword(page, '-s11');
        await clickTableName(page, 'bqa-s11-*-auth');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '114-secret-auth',);
      },
    );
    
    await runStep(
      'INT-VLA-117 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 5] MariaDB StatefulSet 배포',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '스테이트풀셋');

        await searchByKeyword(page, '-s11');
        await clickTableName(page, 'bqa-s11-*-mariadb');
        await page.waitForTimeout(2_000);
        await captureStep( page, testInfo, '117-statefulset-mariadb',);
      },
    );
    
    await runStep(
      'INT-VLA-120 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB StatefulSet 이미지 롤백',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '파드');
  
        await searchByKeyword(page, '-s11');
        await clickTableName(page, 'bqa-s11-*-mariadb-0');

        await runPodTerminalCommand(
          page,
          '/opt/bitnami/mariadb/bin/mariadb -uroot -pCloud1234',
          undefined,
          {
            retryUntil: /MariaDB \[/,
            timeout: 180_000,
          },
        );
        await runPodTerminalCommand(page, 'USE testdb;');
        await runPodTerminalCommand(page, 'SELECT * FROM t1;');

        await captureStep( page, testInfo, '120-image-rollback',);
      },
    );

    await runStep(
      'INT-VLA-118 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] MariaDB 데이터 지속성 확인',
      async () => {
        await clickMenuItem( page, '컨테이너 관리', );
        await clickTab(page, '파드');

        await searchByKeyword(page, '-s11');
        await deleteTableRowsByNamespace(page, { name: 'bqa-s11-*-mariadb-0' });  //pod 삭제
        await page.waitForTimeout(30_000);

        await page.reload();
        await searchByKeyword(page, '-s11');
        await clickTableName(page, 'bqa-s11-*-mariadb-0');

        await runPodTerminalCommand(
          page,
          '/opt/bitnami/mariadb/bin/mariadb -uroot -pCloud1234',
          undefined,
          {
            retryUntil: /MariaDB \[/,
            timeout: 180_000,
          },
        );
        await runPodTerminalCommand(page, 'USE testdb;');
        await runPodTerminalCommand(page, 'SELECT * FROM t1;');
        await captureStep( page, testInfo, '118-data-consistency',);
      },
    );

    await runStep(
      'INT-VLA-119 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드',
      async () => { 
        await clickMenuItem( page, '작업 관리', );

        await searchByKeyword(page, '-s11');
        await clickTableName(page, 'bqa-s11-*-upgrade');
        await clickTab(page, 'YAML');
        await scrollYamlEditor(page,900);  //yaml 스크롤 아래로 내리기

        await captureStep( page, testInfo, '119-image-upgrade',);
      },
    );
  },
);

