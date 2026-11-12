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
  reloadPage,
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
  clickCatalogCard,
  closeRevisionYamlDialog,
  confirmScenarioPreconditions,
  createS9HelmCatalog,
  editSetImage,
  getStorageClassName,
  installS9HelmCatalog,
  openRevisionYamlAndRevealImageTag,
  selectStorageClass,
  setImageRegistryFromHarborUrl,
} from '../viola-common/s9_s11';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S9. Helm 기반 MariaDB 배포·업그레이드·롤백',
  async ({ page }, testInfo) => {
    test.setTimeout(600_000);
    await confirmScenarioPreconditions('s09');
    await ensureViolaCluster(page);
    setImageRegistryFromHarborUrl();
    await selectStorageClass(page, { includePvPvc: true, });

    const mariadbLogin = `/opt/bitnami/mariadb/bin/mariadb -uroot -p${getYamlVar('s09', 'DB_ROOT_PASSWORD')}`;

    await runStep(
      'INT-VLA-095 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백1] mariabd helm chart 이미지 추가 및 확인',
      async () => {
        await step(1, 2, 'Docker 이미지 확인', async () => {
          await openCatalogScreen(page, 'ImageRepository');
          await searchByKeyword(page, 'viola-managed-registry');
          await clickTableName(page, 'viola-managed-registry');
          await clickTableName(page, 'library');
          await clickTableName(page, 'mariadb');
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '095-image');
        });
        await step(2, 2, 'Helm 차트 확인', async () => {
          await openCatalogScreen(page, 'ImageRepository');
          await searchByKeyword(page, 'viola-managed-registry');
          await clickTableName(page, 'viola-managed-registry');
          await clickTableName(page, 'charts');
          await clickTableName(page, 'mariadb');
          await page.waitForTimeout(2_000);
          //await captureStep(page, testInfo, '095-helm-charts');
        });
      },
    );

    await runStep(
      'INT-VLA-096 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백2] MariaDB 스토리지 준비 (StorageClass 선택 또는 PV/PVC)',
      async () => {
        if (getStorageClassName() === 'pv/pvc') {
          await step(1, 2, 'PV 생성 및 확인', async () => {
            await openCatalogScreen(page, 'PersistentVolume');
            await createResourceFromYaml(page, 's09/pv.yaml');
            await page.waitForTimeout(3_000);
            await searchByKeyword(page, getYamlVar('s09', 'PV_NAME'));
            //await captureStep(page, testInfo, '096-pv');
          });
          await step(2, 2, 'PVC 생성 및 확인', async () => {
            await openCatalogScreen(page, 'PersistentVolumeClaim');
            await createResourceFromYaml(page, 's09/pvc.yaml');
            await page.waitForTimeout(10_000);  //bound 상태 확인을 위한 대기
            await page.reload();
            await searchByKeyword(page, getYamlVar('s09', 'PVC_NAME'));
            await captureStep(page, testInfo, '096-pvc');
          });
          return;
        }

        await step(1, 2, 'StorageClass 화면 이동', async () => {
          await openCatalogScreen(page, 'StorageClass');
          await searchByKeyword(page, getYamlVar('s09', 'STORAGE_CLASS_NAME'));
        });
        await step(2, 2, 'StorageClass 확인', async () => {
          await clickTableName(page, getYamlVar('s09', 'STORAGE_CLASS_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '096-csi-storageclass');
        });
      },
    );

    await runStep(
      'INT-VLA-097 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백3] mariadb를 위한 Secret 생성',
      async () => {
        await step(1, 2, 'Secret 생성', async () => {
          await openCatalogScreen(page, 'Secret');
          await createResourceFromYaml(page, 's09/secret.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Secret 생성 확인', async () => {
          await searchByKeyword(page, getYamlVar('s09', 'SECRET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'SECRET_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '097-secret-auth');
        });
      },
    );

    await runStep(
      'INT-VLA-098 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백4] 카탈로그 생성',
      async () => {
        await step(1, 2, '카탈로그 생성', async () => {
          await openCatalogScreen(page, 'CatalogHub');
          await createS9HelmCatalog(page);
        });
        await step(2, 2, '카탈로그 생성 확인', async () => {
          await openCatalogScreen(page, 'CatalogHub');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_HUB_NAME'));
          await clickCatalogCard(page, getYamlVar('s09', 'CATALOG_HUB_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '098-catalog');
        });
      },
    );

    const catalogInstalled = await runStep(  // INT-VLA-099가 실패하면 그 뒤 단계는 실행하지 않고 BLOCK
      'INT-VLA-099 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백5] 카탈로그 설치',
      async () => {
        await step(1, 2, '카탈로그 설치', async () => {
          await openCatalogScreen(page, 'CatalogHub');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_HUB_NAME'));
          await clickCatalogCard(page, getYamlVar('s09', 'CATALOG_HUB_NAME'));
          await installS9HelmCatalog(page);
        });
        await step(2, 2, '카탈로그 설치 확인', async () => {
          console.log(' \n >> 카탈로그 설치 완료까지 2분 대기...');
          await page.waitForTimeout(120_000);   //catalog 설치 완료까지 대기
          await reloadPage(page);
          await openCatalogScreen(page, 'CatalogDeploy');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '099-catalog-deploy');
        });
      },
    );

    if (!catalogInstalled) {
      return;
    }

    await runStep(
      'INT-VLA-100 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백6] 배포 확인',
      async () => {
        const checkPvc = getStorageClassName() !== 'pv/pvc';
        const total = checkPvc ? 4 : 3;

        await step(1, total, 'StatefulSet 확인', async () => {
          await openCatalogScreen(page, 'StatefulSet');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '100-statefulset');
        });
        await step(2, total, 'ConfigMap 확인', async () => {
          await openCatalogScreen(page, 'ConfigMap');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await page.waitForTimeout(3_000);
          //await captureStep(page, testInfo, '100-configmap');
        });
        await step(3, total, 'Service 확인', async () => {
          await openCatalogScreen(page, 'Service');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await page.waitForTimeout(3_000);
          //await captureStep(page, testInfo, '100-service');
        });

        if (!checkPvc) {
          return;
        }

        await step(4, total, 'PVC  생성 확인', async () => {
          await openCatalogScreen(page, 'PersistentVolumeClaim');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await page.waitForTimeout(3_000);
          //await captureStep(page, testInfo, '100-pvc');
        });
      },
    );

    await runStep(
      'INT-VLA-101 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백7] db 생성',
      async () => {
        await step(1, 2, 'Pod 재시작', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await deleteTableRowsByNamespace(page, { name: `${getYamlVar('s09', 'CATALOG_STATEFULSET_NAME')}-0` });
          console.log(' \n >> Pod 재시작까지 40초 대기...');
          await page.waitForTimeout(40_000); //pod 재시작까지 대기
          await page.reload();
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, `${getYamlVar('s09', 'CATALOG_STATEFULSET_NAME')}-0`);
        });
        await step(2, 2, 'DB 확인', async () => {
          await runPodTerminalCommand( page, mariadbLogin, undefined, {retryUntil: /MariaDB \[/,timeout: 180_000, },);
          await runPodTerminalCommand(page, 'use bqa_test_db;', /Database changed/, { retry: true, });
          await runPodTerminalCommand(page, 'select * from customers;', /Carol/, { retry: true, });
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '101-db-check');
        });
      },
    );

    await runStep(
      'INT-VLA-102 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백8] 배포 수정 - 이미지 버전 업데이트',
      async () => {
        await step(1, 2, 'MariaDB 이미지 버전 업데이트', async () => {
          await openCatalogScreen(page, 'CatalogDeploy');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await editSetImage( page, getYamlVar('s09', 'IMAGE_TAG_INITIAL'), getYamlVar('s09', 'IMAGE_TAG_UPGRADE'), { catalog: true,  },);
          console.log(' \n >> 배포 수정 완료까지 1분 대기...');
          await page.waitForTimeout(60_000);
          await page.reload();
        });
        await step(2, 2, '수정 이력 확인', async () => {
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTab(page, '수정 이력');
          await openRevisionYamlAndRevealImageTag(page, 2);
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '102-deployment-update');
          await closeRevisionYamlDialog(page);
        });
      },
    );

    await runStep(
      'INT-VLA-103 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백9] db 추가',
      async () => {
        await step(1, 2, 'Job 생성 - DB 추가', async () => {
          await openCatalogScreen(page, 'Job');
          await createResourceFromYaml(page, 's09/job.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(2, 2, 'Job 생성 확인 - DB 추가 확인', async () => {
          await searchByKeyword(page, getYamlVar('s09', 'JOB_NAME'));
          await clickTableName(page, getYamlVar('s09', 'JOB_NAME'));
          await page.waitForTimeout(2_000);
          await captureStep(page, testInfo, '103-db-update');
        });
      },
    );

    await runStep(
      'INT-VLA-104 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백10] 배포 수정 - 이전버전으로 이미지 버전 롤백',
      async () => {
        await step(1, 2, 'MariaDB 이미지 롤백', async () => {
          await openCatalogScreen(page, 'CatalogDeploy');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await editSetImage( page, getYamlVar('s09', 'IMAGE_TAG_UPGRADE'), getYamlVar('s09', 'IMAGE_TAG_INITIAL'), { catalog: true, });
          console.log(' \n >> 배포 수정 완료까지 1분 대기...');
          await page.waitForTimeout(60_000);
          await page.reload();
        });
        await step(2, 2, '수정 이력 확인', async () => {
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTab(page, '수정 이력');
          await openRevisionYamlAndRevealImageTag(page, 3);
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '104-deployment-rollback');
          await closeRevisionYamlDialog(page);
        });
      },
    );

    await runStep(
      'INT-VLA-105 | [Helm 기반 MariaDB 서비스 배포 및 버전 업그레이드·롤백11] db data 확인',
      async () => {
        await step(1, 2, 'Pod 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s09', 'CATALOG_STATEFULSET_NAME'));
          await clickTableName(page, `${getYamlVar('s09', 'CATALOG_STATEFULSET_NAME')}-0`);
        });
        await step(2, 2, 'DB 접속 및 데이터 확인', async () => {
          await runPodTerminalCommand( page,mariadbLogin, undefined,{ retryUntil: /MariaDB \[/, timeout: 180_000,  },);
          await runPodTerminalCommand(page, 'use bqa_test_db;', /Database changed/, { retry: true, });
          await runPodTerminalCommand(page, 'select * from customers;', /Cindy /, { retry: true, });
          await captureStep(page, testInfo, '105-db-data-check');
        });
      },
    );
  },
);
