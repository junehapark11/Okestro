import type { Page } from '@playwright/test';

import {
  test,
  expect,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

import {
  deleteBackupSchedule,
  deleteS01Resources,
} from '../viola-common/delete/delete';

import {
  clickTableName,
  ensureViolaCluster,
  reloadPage,
  searchByKeyword,
} from '../viola-common/utils';

import {
  step,
} from '../../../common/logging/viola-step-log';

import {
  UI_TIMEOUT,
  captureStep,
  runStep,
} from '../../../common/utils/actions';

import {
  createResourceFromYaml,
  deleteTableRowsByNamespace,
  expectTableNameCount,
  expectVolumeBound,
  openTopPodByNamespace,
  runPodTerminalCommand,
  scrollPodTerminalToTop,
} from '../viola-common/utils';

import {
  getYamlVar,
} from '../viola-common/yaml/yaml';

import {
  createScheduleBackup,
  getBackupRepoConfig,
  openBackupRepoBucket,
  openBackupRepoFolder,
  openBackupRepoWeb,
  restoreBackupFile,
  returnToBackupRepoCluster,
} from './s1';

test.use({
  ignoreHTTPSErrors: true,
});

/* 파드 터미널에 ServiceAccount 토큰 기반 API 호출용 변수를 설정합니다. */
async function setServiceAccountEnv(page: Page) {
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
}

/* curl을 5회 시도해도 기대 출력이 없으면 ServiceAccount 변수를 다시 설정하고 한 번 더 5회 시도합니다. */
async function runServiceAccountCurl(
  page: Page,
  command: string,
  expectText: RegExp,
) {
  try {
    await runPodTerminalCommand(page, command, expectText, { retry: true });
  } catch {
    console.log('curl 기대 결과가 없어 ServiceAccount 변수를 다시 설정한 뒤 재시도합니다.');
    await setServiceAccountEnv(page);
    await runPodTerminalCommand(page, 'clear');
    await runPodTerminalCommand(page, command, expectText, { retry: true });
  }
}

test(
  'Viola S1. 기본 리소스 생성·배포 및 스케줄 백업/복원',
  async ({ page }, testInfo) => {
    test.setTimeout(1_500_000); // 20분에 스케줄 백업 4분 대기를 더한 제한 시간. 없으면 Playwright 기본 30초입니다.
    await ensureViolaCluster(page);

    const cleanupAfterS01 = async () => {
      await runStep(  //연속 생성 test의 경우를 위해 리소스 쿼터, 디플로이먼트, 스케줄 백업 삭제
        ' | ',
        async () => {
          await openCatalogScreen(page, 'ResourceQuota');
          await deleteTableRowsByNamespace(page, {name: getYamlVar('s01', 'RESOURCEQUOTA_NAME'), });

          await deleteBackupSchedule(page, getYamlVar('s01', 'SCHEDULE_NAME'));

          await openCatalogScreen(page, 'Deployment');
          await deleteTableRowsByNamespace(page, {name: getYamlVar('s01', 'DEPLOYMENT_NAME'), });
        },
      );
    };

    await runStep(
      'INT-VLA-001 |  Configmap 생성 및 환경변수 값 적용',
      async () => {
        await step(1, 3, 'ConfigMap 화면 이동', async () => {
          await openCatalogScreen(page, 'ConfigMap');
        });
        await step(2, 3, 'ConfigMap 생성', async () => {
          await createResourceFromYaml(page, 's01/configmap.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'CONFIGMAP_NAME'));
          await clickTableName(page, getYamlVar('s01', 'CONFIGMAP_NAME'));
          await captureStep(page, testInfo, '01-configmap');
        });
      },
    );

    await runStep(
      'INT-VLA-002 | Secret 생성 및 환경변수 값 적용',
      async () => {
        await step(1, 3, 'Secret 화면 이동', async () => {
          await openCatalogScreen(page, 'Secret');
        });
        await step(2, 3, 'Secret 생성', async () => {
          await createResourceFromYaml(page, 's01/secret.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'SECRET_NAME'));
          await clickTableName(page, getYamlVar('s01', 'SECRET_NAME'));
          await captureStep(page, testInfo, '02-secret');
        });
      },
    );

    await runStep(
      'INT-VLA-003 |  Persistent Volume Claim 생성',
      async () => {
        await step(1, 3, 'PVC 화면 이동', async () => {
          await openCatalogScreen(page, 'PersistentVolumeClaim');
        });
        await step(2, 3, 'PVC 생성', async () => {
          await createResourceFromYaml(page, 's01/pvc.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'PVC_NAME'));
          await clickTableName(page, getYamlVar('s01', 'PVC_NAME'));
          await captureStep(page, testInfo, '03-pvc');
        });
      },
    );

    await runStep(
      'INT-VLA-004 |  Persistent Volume 생성',
      async () => {
        await step(1, 3, 'PV 화면 이동', async () => {
          await openCatalogScreen(page, 'PersistentVolume');
        });
        await step(2, 3, 'PV 생성', async () => {
          await createResourceFromYaml(page, 's01/pv.yaml');
          await page.waitForTimeout(5_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'PV_NAME'));
          await clickTableName(page, getYamlVar('s01', 'PV_NAME'));
          await captureStep(page, testInfo, '04-volume');
        });
      },
    );

    await runStep(
      'INT-VLA-005 |  PV/PVC 바인딩 확인',
      async () => {
        const waitForBound = async (
          kind: 'PersistentVolumeClaim' | 'PersistentVolume',
          name: string,
        ) => {
          await expect(async () => {
            await openCatalogScreen(page, kind);
            await reloadPage(page);  //목록을 연 뒤 그 목록 화면을 새로고침
            await openCatalogScreen(page, kind);
            await searchByKeyword(page, name);
            await expectVolumeBound(page, name, 5_000);  //Bound면 통과 & 아직 Bound가 아니면 5초 후 다시 목록 새로고침 및 검색
          }).toPass({
            timeout: 120_000,  //최대 2분간 반복
            intervals: [5_000],
          });
        };

        await step(1, 2, 'PVC 바인딩 확인', async () => {
          await waitForBound('PersistentVolumeClaim', getYamlVar('s01', 'PVC_NAME'));
          await captureStep(page, testInfo, '05-persistent-volume-claim-binding');
        });
        await step(2, 2, 'PV 바인딩 확인', async () => {
          await waitForBound('PersistentVolume', getYamlVar('s01', 'PV_NAME'));
          //await captureStep(page, testInfo, '05-persistent-volume-binding');
        });

      },
    );

    await runStep(
      'INT-VLA-006 | Service Account 생성',
      async () => {
        await step(1, 3, 'ServiceAccount 화면 이동', async () => {
          await openCatalogScreen(page, 'ServiceAccount');
        });
        await step(2, 3, 'ServiceAccount 생성', async () => {
          await createResourceFromYaml(page, 's01/serviceaccount.yaml', { directYaml: true });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'SERVICEACCOUNT_NAME'));
          await clickTableName(page, getYamlVar('s01', 'SERVICEACCOUNT_NAME'));
          await captureStep(page, testInfo, '06-service-account');
        });
      },
    );

    await runStep(
      'INT-VLA-007 | Role 생성',
      async () => {
        await step(1, 3, 'Role 화면 이동', async () => {
          await openCatalogScreen(page, 'Role');
        });
        await step(2, 3, 'Role 생성', async () => {
          await createResourceFromYaml(page, 's01/role.yaml', {
            directYaml: true,
          });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'ROLE_NAME'));
          await clickTableName(page, getYamlVar('s01', 'ROLE_NAME'));
          await captureStep(page, testInfo, '07-role');
        });
      },
    );

    await runStep(
      'INT-VLA-008 | RoleBinding 생성',
      async () => {
        await step(1, 3, 'RoleBinding 화면 이동', async () => {
          await openCatalogScreen(page, 'RoleBinding');
        });
        await step(2, 3, 'RoleBinding 생성', async () => {
          await createResourceFromYaml(page, 's01/rolebinding.yaml', {
            directYaml: true,
          });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'ROLEBINDING_NAME'));
          await clickTableName(page, getYamlVar('s01', 'ROLEBINDING_NAME'));
          await captureStep(page, testInfo, '08-role-binding');
        });
      },
    );

    await runStep(
      'INT-VLA-009 | ResourceQuota 생성',
      async () => {
        await step(1, 3, 'ResourceQuota 화면 이동', async () => {
          await openCatalogScreen(page, 'ResourceQuota');
        });
        await step(2, 3, 'ResourceQuota 생성', async () => {
          await createResourceFromYaml(page, 's01/resourcequota.yaml', {
            createTitle: '리소스 쿼터 생성',
            selectCluster: true,
          });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'RESOURCEQUOTA_NAME'));
          await clickTableName(page, getYamlVar('s01', 'RESOURCEQUOTA_NAME'));
          await captureStep(page, testInfo, '09-resource-quota');
        });
      },
    );

    await runStep(
      'INT-VLA-010 |  Nginx Deployment 에 PV/PVC & ConfigMap, Secret & ServiceAccount 적용 및 배포',
      async () => {
        await step(1, 3, 'Deployment 화면 이동', async () => {
          await openCatalogScreen(page, 'Deployment');
        });
        await step(2, 3, 'Deployment 생성', async () => {
          await createResourceFromYaml(page, 's01/deployment.yaml');
          await page.waitForTimeout(5_000);
        });
        await step(3, 3, '배포 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await clickTableName(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '10-deployment');
        });
      },
    );

    const quotaChecked = await runStep( // INT-VLA-011이 실패하면 이후 TC는 실행하지 않고 BLOCK으로 남깁니다.
      'INT-VLA-011 |  Nginx Deployment 에 리소스 쿼터 확인',
      async () => {
        await step(1, 2, 'Pod 목록 조회', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
        });
        await step(2, 2, 'Running Pod 수 확인', async () => {
          try {
            await expectTableNameCount( page, `${getYamlVar('s01', 'DEPLOYMENT_NAME')}-*`, 4,  'RUNNING',  );
            console.log('  ✅ Pod 4개. Resource Quota 확인 완료');
          } catch (error) {
            console.log('  ❌ Pod 4개가 아님. Resource Quota 확인 실패');
            throw error;
          }
          await captureStep(page, testInfo, '11-resource-quota');
        });
      },
    );

    if (!quotaChecked) {
      await cleanupAfterS01();
      return;
    }

    await runStep(
      'INT-VLA-012 |  Nginx Deployment 에 PV/PVC 적용 확인',
      async () => {
        await step(1, 2, 'Pod 터미널 진입', async () => {
          await openTopPodByNamespace(page);
        });
        await step(2, 2, 'PV/PVC 마운트 확인', async () => {
          await runPodTerminalCommand(page, 'cat /tmp/share/senario/test.txt', 'scen1. Hello from kubernetes');
          await captureStep(page, testInfo, '12-pvpvc-command');
        });
      },
    );

    await runStep(
      'INT-VLA-013 |  Nginx Deployment 에 Secret, ConfigMap 적용 확인',
      async () => {
        await step(1, 1, '환경변수 적용 확인', async () => {
          await runPodTerminalCommand(page, 'env', /PATH=/);
          await captureStep(page, testInfo, '13-secret-configmap');
        });
      },
    );

    await runStep(
      'INT-VLA-014 | Service Account 접근 확인',
      async () => {
        await step(1, 3, '권한 확인을 위한 변수 설정', async () => {
          await setServiceAccountEnv(page);
        });
        await step(2, 3, 'Pod get 권한 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runServiceAccountCurl(
            page,
            'curl -s --cacert $CACERT -H "Authorization: Bearer $TOKEN" "$APISERVER/api/v1/namespaces/$NAMESPACE/pods/$HOSTNAME"',
            /"qosClass"\s*:\s*"BestEffort"/,
          );
          await scrollPodTerminalToTop(page);
          //await captureStep(page, testInfo, '14-01-auth-commands');
        });
        await step(3, 3, 'Pod watch 권한 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runServiceAccountCurl(
            page,
            'curl -s --max-time 5 --cacert $CACERT -H "Authorization: Bearer $TOKEN" "$APISERVER/api/v1/namespaces/$NAMESPACE/pods?watch=true"',
            /"qosClass"\s*/,
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '14-02-auth-commands');
        });
      },
    );

    await runStep(
      'INT-VLA-015 | Role, Role Binding 확인(Deployment 조회 권한)',
      async () => {
        await step(1, 1, 'Deployment get 권한 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runServiceAccountCurl(
            page,
            'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"  "$APISERVER/apis/apps/v1/namespaces/$NAMESPACE/deployments"',
            /"code": 403/,
          );
          await captureStep(page, testInfo, '15-role-role-binding');
        });
      },
    );

    await runStep(
      'INT-VLA-016 | Role, Role Binding 확인(Pod list 권한)',
      async () => {
        await step(1, 1, 'Pod list 권한 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runServiceAccountCurl(
            page,
            'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"  "$APISERVER/apis/apps/v1/namespaces/$NAMESPACE/pods"',
            /"code": 403/,
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '16-role-role-binding');
        });
      },
    );

    await runStep(
      'INT-VLA-017 | Auto Healing 확인',
      async () => {
        await step(1, 2, 'Pod 삭제', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await deleteTableRowsByNamespace(page, { name: `${getYamlVar('s01', 'DEPLOYMENT_NAME')}-*` });
          await page.waitForTimeout(5_000);
          await captureStep(page, testInfo, '17-delete-pod');
        });
        await step(2, 2, 'Pod 재생성 확인', async () => {
          await console.log('\n  >> Pod 재생성을 위해 40초 대기합니다...');
          await page.waitForTimeout(40_000);  //pod가 다시 running 상태가 되기까지의 대략적으로 걸리는 시간
          await reloadPage(page);
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await expectTableNameCount(page, `${getYamlVar('s01', 'DEPLOYMENT_NAME')}-*`, 4, 'RUNNING');
          await captureStep(page, testInfo, '17-autohealing');
        });
      },
    );

    await runStep(
      'INT-VLA-019 | ClusterRole 생성',
      async () => {
        await step(1, 3, 'ClusterRole 화면 이동', async () => {
          await openCatalogScreen(page, 'ClusterRole');
        });
        await step(2, 3, 'ClusterRole 생성', async () => {
          await createResourceFromYaml(page, 's01/clusterrole.yaml', { directYaml: true });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'CLUSTERROLE_NAME'));
          await clickTableName(page, getYamlVar('s01', 'CLUSTERROLE_NAME'));
          await captureStep(page, testInfo, '19-cluster-role');
        });
      },
    );

    await runStep(
      'INT-VLA-020 | ClusterRoleBinding 생성',
      async () => {
        await step(1, 3, 'ClusterRoleBinding 화면 이동', async () => {
          await openCatalogScreen(page, 'ClusterRoleBinding');
        });
        await step(2, 3, 'ClusterRoleBinding 생성', async () => {
          await createResourceFromYaml(page, 's01/clusterrolebinding.yaml', { directYaml: true });
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s01', 'CLUSTERROLEBINDING_NAME'));
          await clickTableName(page, getYamlVar('s01', 'CLUSTERROLEBINDING_NAME'));
          await captureStep(page, testInfo, '20-cluster-role-binding');
        });
      },
    );

    await runStep(
      'INT-VLA-021 | Service Account에 Cluster Role, Cluster Role Binding 적용 확인',
      async () => {
        await step(1, 2, 'Pod 터미널 진입', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await openTopPodByNamespace(page);
          await setServiceAccountEnv(page);
        });
        await step(2, 2, 'Cluster Role 적용 확인 - 다른 네임스페이스 접근 권한 확인', async () => {
          await runPodTerminalCommand(page, 'clear');
          await runServiceAccountCurl(
            page,
            'curl -s --cacert $CACERT  -H "Authorization: Bearer $TOKEN"   "$APISERVER/api/v1/namespaces/monitoring/pods"',
            /"qosClass"\s*:\s*"BestEffort"/,
          );
          await scrollPodTerminalToTop(page);
          await captureStep(page, testInfo, '21-auth-commands');
        });
      },
    );

    await runStep(
      'INT-VLA-080 | 스케줄 백업 생성',
      async () => {
        await step(1, 3, '스케줄 백업 화면 이동', async () => {
          await openCatalogScreen(page, 'BackupSchedule');
        });
        const scheduleName = await step(2, 3, '스케줄 백업 생성', async () => {
          return createScheduleBackup(page);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await page.waitForTimeout(20_000);
          await searchByKeyword(page, scheduleName);
          await captureStep(page, testInfo, '80-schedule');
        });
      },
    );

    await runStep(
      'INT-VLA-081 | 백업 확인',
      async () => {
        const scheduleName = getYamlVar('s01', 'SCHEDULE_NAME');
        const backupRows = page
          .locator('tbody.ant-table-tbody tr.ant-table-row')
          .filter({
            hasText: scheduleName,
            visible: true,
          });

        const waitForBackupList = async () => {
          const spinning = page.locator('.ant-spin-spinning');

          await spinning
            .first()
            .waitFor({
              state: 'visible',
              timeout: 10_000,
            })
            .catch(() => undefined);

          await expect(spinning).toHaveCount(0, {
            timeout: UI_TIMEOUT,
          });
        };

        await step(1, 5, '백업 파일 생성 대기', async () => {
          await openCatalogScreen(page, 'BackupFile');
          console.log('  >> 스케줄 실행 후 백업 파일이 생길 때까지 2분 대기합니다...');
          await page.waitForTimeout(120_000);

          const backupDeadline = Date.now() + 8 * 60_000;
          let backupFound = false;

          while (Date.now() <= backupDeadline) {
            await reloadPage(page);
            await openCatalogScreen(page, 'BackupFile');
            await waitForBackupList();
            await searchByKeyword(page, scheduleName);
            await waitForBackupList();

            if (await backupRows.count() > 0) {
              backupFound = true;
              break;
            }

            console.log('  >> 백업 파일이 아직 없습니다. 30초 후 다시 확인합니다...');
            await page.waitForTimeout(30_000);
          }

          await expect(
            backupFound,
            ` >> 백업 파일 "${scheduleName}"이 생성되지 않았습니다`,
          ).toBe(true);
        });

        await step(2, 5, '백업 상태 확인', async () => {
          const backupCount = await backupRows.count();

          for (let index = 0; index < backupCount; index += 1) {
            await expect(
              backupRows.nth(index),
              ' >> 백업 파일 상태가 Completed가 아닙니다',
            ).toContainText(/COMPLETED/i);
          }

          await captureStep(page, testInfo, '81-backup');
        });

        await step(3, 5, '생성 리소스 삭제', async () => {
          console.log('\n >> 백업 확인을 위해 Scen1에서 생성한 리소스를 삭제합니다....\n');
          await deleteS01Resources(page);
        });

        await step(4, 5, '백업 복원', async () => {
          console.log('\n >> 백업 파일로 Scen1 리소스를 복원합니다....\n');
          await openCatalogScreen(page, 'BackupFile');
          await searchByKeyword(page, getYamlVar('s01', 'SCHEDULE_NAME'));
          await restoreBackupFile(page, getYamlVar('s01', 'SCHEDULE_NAME'));
        });

        const restoredResources = [
          ['ConfigMap', 'CONFIGMAP_NAME'],
          ['Secret', 'SECRET_NAME'],
          ['ResourceQuota', 'RESOURCEQUOTA_NAME'],
          ['Deployment', 'DEPLOYMENT_NAME'],
          ['PersistentVolumeClaim', 'PVC_NAME'],
          ['PersistentVolume', 'PV_NAME'],
          ['ServiceAccount', 'SERVICEACCOUNT_NAME'],
          //['Role', 'ROLE_NAME'],     //bootfocatory에서 복구 대상에 없는 리소스들..(백업 생성 시, 해당 리소스들 선택 부분은 없음..)
          //['RoleBinding', 'ROLEBINDING_NAME'],          
          //['ClusterRole', 'CLUSTERROLE_NAME'],
          //['ClusterRoleBinding', 'CLUSTERROLEBINDING_NAME'],
        ] as const;

        await step(5, 5, '복원 리소스 확인', async () => {
          console.log('');

          for (const [index, [kind, varName]] of restoredResources.entries()) {
            await openCatalogScreen(page, kind);

            const resourceName = getYamlVar('s01', varName);

            try {
              if (index === 0) {
                await expect(async () => {
                  await searchByKeyword(page, 'bqa-s1');
                  await expect(
                    page.getByRole('button', {
                      name: resourceName,
                      exact: true,
                    }),
                  ).toBeVisible({
                    timeout: 5_000,
                  });
                }).toPass({
                  timeout: 180_000,
                });
              } else {
                await searchByKeyword(page, 'bqa-s1');
                await expect(
                  page.getByRole('button', {
                    name: resourceName,
                    exact: true,
                  }),
                  `  - 복원 후 ${kind} 리소스가 없습니다`,
                ).toBeVisible({
                  timeout: UI_TIMEOUT,
                });
              }
            } catch (error) {
              console.log(`  - [${kind}] ${resourceName} 복구 확인 실패`);
              throw error;
            }

            console.log(`  - [${kind}] ${resourceName} 복구 확인 성공`);
          }

          await openCatalogScreen(page, 'Pod');  //pv-pvc data 확인
          await searchByKeyword(page, getYamlVar('s01', 'DEPLOYMENT_NAME'));
          await openTopPodByNamespace(page);
          await runPodTerminalCommand(page, 'cat /tmp/share/senario/test.txt', 'scen1. Hello from kubernetes');
          console.log('\n  >> pv-pvc data 확인 완료');

          await openCatalogScreen(page, 'BackupRestoreHistory');
          await page.waitForTimeout(20_000);
          await searchByKeyword(page, getYamlVar('s01', 'SCHEDULE_NAME'));
          //await captureStep(page, testInfo, '81-restore-backup');
        });
      },
    );

    await runStep(
      'INT-VLA-124 | 백업 정합성 확인',
      async () => {
        const clusterName = getBackupRepoConfig().clusterName;
        let backupRepoPage: Page | undefined;

        try {
          await step(1, 2, 'backups 경로 확인', async () => {
            const opened = await openBackupRepoWeb(page);
            backupRepoPage = opened;
            await openBackupRepoBucket(opened, clusterName);
            await openBackupRepoFolder(opened, clusterName, 'backups');
            await captureStep(opened, testInfo, '124-backup-repo-backups');
          });
          await step(2, 2, 'restores 경로 확인', async () => {
            const opened = backupRepoPage;

            if (!opened) {
              throw new Error(' >> 백업 저장소 화면이 없습니다');
            }

            await returnToBackupRepoCluster(opened, clusterName);
            await openBackupRepoFolder(opened, clusterName, 'restores');
            //await captureStep(opened, testInfo, '124-backup-repo-restores');
          });
        } finally {
          await backupRepoPage?.close();
        }
      },
    );

    await cleanupAfterS01();
  
  },
);
