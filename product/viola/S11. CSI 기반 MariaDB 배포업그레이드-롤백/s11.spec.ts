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
  getNamespace,
  runPodTerminalCommand,
  scrollYamlEditor,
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
  confirmScenario11Preconditions,
  editStatefulSetImage,
  selectStorageClass,
  setImageRegistryFromHarborUrl,
} from '../viola-common/s9_s11';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S11. CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 완료',
  async ({ page }, testInfo) => {
    test.setTimeout(900_000);
    await confirmScenario11Preconditions();
    await ensureViolaCluster(page);
    setImageRegistryFromHarborUrl();  //harbor url nginx-golden -> mariadb로 변경하는 함수
    await selectStorageClass(page, { includePvPvc: false });  //StorageClass 선택

    await runStep(
      'INT-VLA-113 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 1] 고객사 CSI StorageClass 설치 확인',
      async () => {
        await openCatalogScreen(page, 'StorageClass');
        await searchByKeyword(page, getYamlVar('s11', 'STORAGE_CLASS_NAME'));
        await clickTableName(page, getYamlVar('s11', 'STORAGE_CLASS_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '113-csi-storageclass');

        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, 'helm-controller');
        await clickTableName(page, 'helm-controller');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '113-helm-controller');
      },
    );

    await runStep(
      'INT-VLA-114 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 2] MariaDB를 위한 Secret 생성',
      async () => {
        await openCatalogScreen(page, 'Secret');
        await createResourceFromYaml(page, 's11/secret.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, getYamlVar('s11', 'SECRET_NAME'));
        await clickTableName(page, getYamlVar('s11', 'SECRET_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '114-secret-auth');
      },
    );

    await runStep(
      'INT-VLA-116 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 4] MariaDB Service 생성',
      async () => {
        await openCatalogScreen(page, 'Service');
        await createResourceFromYaml(page, 's11/service-headless.yaml');
        await page.waitForTimeout(3_000);

        await openCatalogScreen(page, 'Service');
        await createResourceFromYaml(page, 's11/service.yaml');
        await page.waitForTimeout(3_000);

        await searchByKeyword(page, 'bqa-s11');
        await captureStep(page, testInfo, '116-service');
      },
    );

    await runStep(
      'INT-VLA-117 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 5] MariaDB StatefulSet 배포',
      async () => {
        await openCatalogScreen(page, 'ConfigMap');
        await createResourceFromYaml(page, 's11/configmap.yaml');
        await page.waitForTimeout(3_000);

        await openCatalogScreen(page, 'StatefulSet');
        await createResourceFromYaml(page, 's11/statefulset.yaml');
        await page.waitForTimeout(15_000);

        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '117-statefulset-mariadb');
      },
    );

    await runStep(
      'INT-VLA-115 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 3] 고객사 CSI StorageClass 생성',
      async () => {
        await openCatalogScreen(page, 'StorageClass');
        await searchByKeyword(page, getYamlVar('s11', 'STORAGE_CLASS_NAME'));
        await clickTableName(page, getYamlVar('s11', 'STORAGE_CLASS_NAME'));
        await clickTab(page, '퍼시스턴트 볼륨 클레임');
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '115-csi-storageclass');
      },
    );

    await runStep(
      'INT-VLA-118 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 6] MariaDB 데이터 지속성 확인',
      async () => {
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await deleteTableRowsByNamespace(page, { name: `${getYamlVar('s11', 'STATEFULSET_NAME')}-0`,});
        await page.waitForTimeout(30_000);

        await page.reload();
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, `${getYamlVar('s11', 'STATEFULSET_NAME')}-0`);

        await runPodTerminalCommand(
          page,
          `/opt/bitnami/mariadb/bin/mariadb -uroot -p${getYamlVar('s11', 'DB_ROOT_PASSWORD')}`,
          undefined, { retryUntil: /MariaDB \[/, timeout: 180_000, },
        );
        await runPodTerminalCommand(page, 'USE testdb;', /Database changed/, { retry: true, });
        await runPodTerminalCommand(page, 'SELECT * FROM t1;', /one/, { retry: true, });
        await captureStep(page, testInfo, '118-data-consistency');
      },
    );

    await runStep(
      'INT-VLA-119 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 7] MariaDB 이미지 업그레이드',
      async () => {
        await openCatalogScreen(page, 'StatefulSet');
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await editStatefulSetImage( page, getYamlVar('s11', 'IMAGE_TAG_INITIAL'),  getYamlVar('s11', 'IMAGE_TAG_UPGRADE'),);
        await page.waitForTimeout(10_000);

        await openCatalogScreen(page, 'Job');
        await createResourceFromYaml(page, 's11/job-sql-post-upgrade.yaml');

        await searchByKeyword(page, getYamlVar('s11', 'SQL_CHECK_JOB_NAME'));
        await clickTableName(page, getYamlVar('s11', 'SQL_CHECK_JOB_NAME'));
        await clickTab(page, 'YAML');
        await scrollYamlEditor(page, 900);

        await captureStep(page, testInfo, '119-db-upgrade');
        console.log(' \nMariaDB DB 추가 Job 실행을 위해 1분 대기...');
        await page.waitForTimeout(60_000); //job 완료를 위한 대기

        await openCatalogScreen(page, 'Pod');
        await page.reload();
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, `${getYamlVar('s11', 'STATEFULSET_NAME')}-0`);
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '119-image-upgrade-pod');

        await runPodTerminalCommand(
          page,
          `/opt/bitnami/mariadb/bin/mariadb -uroot -p${getYamlVar('s11', 'DB_ROOT_PASSWORD')}`,
          undefined, { retryUntil: /MariaDB \[/, timeout: 180_000, },
        );
        await runPodTerminalCommand(page, 'USE testdb;', /Database changed/, { retry: true, });
        await runPodTerminalCommand(page, 'SELECT * FROM t1;', /two/, { retry: true, });


        await captureStep(page, testInfo, '119-db-check');
      },
    );

    await runStep(
      'INT-VLA-120 | [CSI 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백 8] MariaDB StatefulSet 이미지 롤백',
      async () => {
        await openCatalogScreen(page, 'StatefulSet');
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await editStatefulSetImage(page, getYamlVar('s11', 'IMAGE_TAG_UPGRADE'), getYamlVar('s11', 'IMAGE_TAG_INITIAL'), );
        await page.waitForTimeout(10_000);
        
        await openCatalogScreen(page, 'Pod');
        await searchByKeyword(page, getYamlVar('s11', 'STATEFULSET_NAME'));
        await clickTableName(page, `${getYamlVar('s11', 'STATEFULSET_NAME')}-0`);
        await page.waitForTimeout(2_000);
        await captureStep(page, testInfo, '120-image-rollback');

        await runPodTerminalCommand(
          page,
          `/opt/bitnami/mariadb/bin/mariadb -uroot -p${getYamlVar('s11', 'DB_ROOT_PASSWORD')}`,
          undefined, { retryUntil: /MariaDB \[/, timeout: 180_000, },
        );
        await runPodTerminalCommand(page, 'USE testdb;', /Database changed/, { retry: true, });
        await runPodTerminalCommand(page, 'SELECT * FROM t1;', /two/, { retry: true, });

        await captureStep(page, testInfo, '120-image-rollback-db-check');
      },
    );
  },
);
