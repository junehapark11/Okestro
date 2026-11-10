import {
  test,
  expect,
} from '../../../common/fixtures';

import { openCatalogScreen } from '../viola-common/yaml/create-from-yaml';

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
  captureStep,
  runStep,
} from '../../../common/utils/actions';

import {
  createResourceFromYaml,
  deleteTableRowsByNamespace,
  expectTableNameCount,
  expectVolumeBound,
  runPodTerminalCommand,
} from '../viola-common/utils';

import {
  downloadPodLog,
  expectStatusCountMatchesTotal,
} from './s2';

import {
  getYamlVar,
} from '../viola-common/yaml/yaml';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola S2. 배치 작업 및 스케줄',
  async ({ page }, testInfo) => {
    test.setTimeout(2_400_000); // CronJob Job 3개 대기 15분과 이후 리소스 확인을 더한 제한 시간
    await ensureViolaCluster(page);

    await runStep(
      'INT-VLA-022 |  Cronjob 스케줄 작성',
      async () => {
        await step(1, 3, 'CronJob 화면 이동', async () => {
          await openCatalogScreen(page, 'CronJob');
        });
        await step(2, 3, 'CronJob 생성', async () => {
          await createResourceFromYaml(page, 's02/cronjob.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s02', 'CRONJOB_NAME'));
          await clickTableName(page, getYamlVar('s02', 'CRONJOB_NAME'));
          await captureStep(page, testInfo, '22-cron-job');
        });
      },
    );

    await runStep(
      'INT-VLA-023 | Cronjob 스케줄링 에 따른 Job 생성 확인',
      async () => {
        await step(1, 2, 'Job 화면 이동', async () => {
          await openCatalogScreen(page, 'Job');
        });
        await step(2, 2, 'Job 3개 생성 확인', async () => {
          console.log('\n  >> CronJob 스케줄에 따라 Job 3개가 생성될 때까지 최대 15분 대기합니다...');
          await expect(async () => {
            await reloadPage(page);
            await openCatalogScreen(page, 'Job');
            await searchByKeyword(page, getYamlVar('s02', 'CRONJOB_NAME'));
            await expectTableNameCount(page, `${getYamlVar('s02', 'CRONJOB_NAME')}-*`, 3, 'SUCCEEDED');
          }).toPass({ timeout: 900_000 });
          await captureStep(page, testInfo, '23-job');
        });
      },
    );

    await runStep(
      'INT-VLA-024 | Job 실행 및 Job 프로세스 진행한 pod 확인',
      async () => {
        await step(1, 2, 'Completed Pod 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'CRONJOB_NAME'));
          await expectTableNameCount(page, `${getYamlVar('s02', 'CRONJOB_NAME')}-*`, 3, 'COMPLETED');
          await captureStep(page, testInfo, '24-cronjob-pod');
        });
        await step(2, 2, 'Pod 로그 확인', async () => {
          await clickTableName(page, `${getYamlVar('s02', 'CRONJOB_NAME')}-*`);
          await page.waitForTimeout(3_000);
          await downloadPodLog(page, testInfo, getYamlVar('s02', 'CONTAINER_NAME'), '24-cronjob-pod');
        });
      },
    );

    await runStep(
      'INT-VLA-025 | job 단독 생성 및 실행 - 정상동작',
      async () => {
        await step(1, 3, '정상 Job 생성', async () => {
          await openCatalogScreen(page, 'Job');
          await createResourceFromYaml(page, 's02/job-success.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 3, 'Pod 완료 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'JOB_SUCCESS_NAME'));
          await expectTableNameCount(page, `${getYamlVar('s02', 'JOB_SUCCESS_NAME')}-*`, 1, 'COMPLETED');
          //await captureStep(page, testInfo, '25-job-success-pod');
          await clickTableName(page, `${getYamlVar('s02', 'JOB_SUCCESS_NAME')}-*`);
          await page.waitForTimeout(2_000);
          await downloadPodLog(page, testInfo, getYamlVar('s02', 'CONTAINER_NAME'), '25-job-success-pod');
        });
        await step(3, 3, 'Job 성공 상태 확인', async () => {
          await openCatalogScreen(page, 'Job');
          await searchByKeyword(page, getYamlVar('s02', 'JOB_SUCCESS_NAME'));
          await expectTableNameCount(page, getYamlVar('s02', 'JOB_SUCCESS_NAME'), 'SUCCEEDED');
          await clickTableName(page, getYamlVar('s02', 'JOB_SUCCESS_NAME'));
          await captureStep(page, testInfo, '25-job-success');
        });
      },
    );

    await runStep(
      'INT-VLA-026 | job 단독 생성 및 실행 - 오류 동작',
      async () => {
        await step(1, 3, '오류 Job 생성', async () => {
          await openCatalogScreen(page, 'Job');
          await createResourceFromYaml(page, 's02/job-fail.yaml');
          await page.waitForTimeout(15_000);
          await reloadPage(page);
        });
        await step(2, 3, 'Job 실패 상태 확인', async () => {
          await searchByKeyword(page, getYamlVar('s02', 'JOB_FAIL_NAME'));
          await expectTableNameCount(page, getYamlVar('s02', 'JOB_FAIL_NAME'), 1, 'FAILED');
          await clickTableName(page, getYamlVar('s02', 'JOB_FAIL_NAME'));
          await page.waitForTimeout(3_000);
          await captureStep(page, testInfo, '26-job-fail');
        });
        await step(3, 3, 'Pod 오류 상태 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'JOB_FAIL_NAME'));
          await expectTableNameCount(page, `${getYamlVar('s02', 'JOB_FAIL_NAME')}-*`, 'STARTERROR');
          //await captureStep(page, testInfo, '26-job-fail-pod');
        });
      },
    );

    await runStep(
      'INT-VLA-027 | DaemonSet 생성 및 수정',
      async () => {
        await step(1, 3, 'DaemonSet 생성', async () => {
          await openCatalogScreen(page, 'DaemonSet');
          await createResourceFromYaml(page, 's02/daemonset.yaml');
          await page.waitForTimeout(10_000);
        });
        await step(2, 3, '실행 상태 확인', async () => {
          await searchByKeyword(page, getYamlVar('s02', 'DAEMONSET_NAME'));
          await expectTableNameCount(page, getYamlVar('s02', 'DAEMONSET_NAME'), 1, 'RUNNING');
          await clickTableName(page, getYamlVar('s02', 'DAEMONSET_NAME'));
          await page.waitForTimeout(3_000);
          await expectStatusCountMatchesTotal(page);
          await captureStep(page, testInfo, '27-daemonset');
        });
        await step(3, 3, 'Pod 로그 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'DAEMONSET_NAME'));
          await clickTableName(page, `${getYamlVar('s02', 'DAEMONSET_NAME')}-*`);
          await downloadPodLog(page, testInfo, getYamlVar('s02', 'CONTAINER_NAME'), '27-daemonset-pod');
          //await captureStep(page, testInfo, '27-daemonset-pod');
        });
      },
    );

    await runStep(
      'INT-VLA-028 | 스토리지 클래스를 대신할 PV 2개 생성',
      async () => {
        await step(1, 3, 'PV 화면 이동', async () => {
          await openCatalogScreen(page, 'PersistentVolume');
        });
        await step(2, 3, 'PV 2개 생성', async () => {
          await createResourceFromYaml(page, 's02/pv1.yaml');
          await page.waitForTimeout(3_000);
          await openCatalogScreen(page, 'PersistentVolume');
          await createResourceFromYaml(page, 's02/pv2.yaml');
          await page.waitForTimeout(3_000);
        });
        await step(3, 3, '생성 결과 확인', async () => {
          await searchByKeyword(page, getYamlVar('s02', 'RUN_STAMP'));
          await captureStep(page, testInfo, '28-pv');
        });
      },
    );

    await runStep(
      'INT-VLA-029 | 스테이트풀셋 상세 확인',
      async () => {
        await step(1, 4, 'StatefulSet 생성', async () => {
          await openCatalogScreen(page, 'StatefulSet');
          await createResourceFromYaml(page, 's02/statefulset.yaml');
          await page.waitForTimeout(15_000);
        });
        await step(2, 4, 'StatefulSet 상태 확인', async () => {
          await searchByKeyword(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await clickTableName(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await expectStatusCountMatchesTotal(page);
          await captureStep(page, testInfo, '29-statefulset');
        });
        await step(3, 4, 'PVC 바인딩 확인', async () => {
          await openCatalogScreen(page, 'PersistentVolumeClaim');
          await searchByKeyword(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await expectVolumeBound(page, `${getYamlVar('s02', 'STATEFULSET_NAME')}-*`);
          //await captureStep(page, testInfo, '29-pvc');
        });
        await step(4, 4, 'Pod 마운트 확인', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await clickTableName(page, `${getYamlVar('s02', 'STATEFULSET_NAME')}-*`);
          await runPodTerminalCommand(page, `cat ${getYamlVar('s02', 'MOUNT_PATH')}/test.txt`, 'Hello from the StatefulSet');
          //await captureStep(page, testInfo, '29-statefulset-pod');
        });
      },
    );

    await runStep(
      'INT-VLA-030 | StatefulSet 데이터 유지 확인',
      async () => {
        await step(1, 2, 'Pod 삭제', async () => {
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await deleteTableRowsByNamespace(page, {
            name: `${getYamlVar('s02', 'STATEFULSET_NAME')}-*`,
          });
          //await captureStep(page, testInfo, '30-statefulset-delete');
        });
        await step(2, 2, '데이터 유지 확인', async () => {
          console.log(' \n >> Pod 재기동까지 40초 대기...');
          await page.waitForTimeout(40_000); //재기동까지 40초 대기
          await reloadPage(page);
          await openCatalogScreen(page, 'Pod');
          await searchByKeyword(page, getYamlVar('s02', 'STATEFULSET_NAME'));
          await clickTableName(page, `${getYamlVar('s02', 'STATEFULSET_NAME')}-*`);
          await runPodTerminalCommand(page, `cat ${getYamlVar('s02', 'MOUNT_PATH')}/test.txt`, 'Hello from the StatefulSet');
          await captureStep(page, testInfo, '30-statefulset-pod');
        });
      },
    );

    await runStep(
      ' | ',
      async () => {
        await openCatalogScreen(page, 'CronJob');
        await deleteTableRowsByNamespace(page, { name: getYamlVar('s02', 'CRONJOB_NAME') });
      },
    );
  },
);
