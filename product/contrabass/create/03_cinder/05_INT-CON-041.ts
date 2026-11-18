import { expect, type BrowserContext, type Page, type TestInfo } from '@playwright/test';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { waitForContrabassListReady } from '../../ui/screen';
import { findTableRow, openRowAction } from '../../ui/table';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { captureStep } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { CinderPage } from '../../support/cinder';
import {
  CINDER_SETTINGS,
  createTrackedCinderResource,
  newCinderResourceName,
} from '../../support/cinder-data';
import { IDS_KEYS, requireIdsEnv, saveIdsEnv, TEST_ENV } from '../../support/env';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

/**
 * 스토리지 > 볼륨 타입 > "QoS Specs" 탭에서 만든 QoS를 검색해 설정 화면을 남긴다.
 * 목록 행에 IOPS 값이 안 보이면 행 작업 "QoS Specs 관리" 창(메타데이터)을 열어 찍고 취소로 닫는다.
 */
async function captureQosSpecsSetting(page: Page, testInfo: TestInfo, qosName: string): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.volumeType);
  const qosTab = page.getByRole('tab', { name: /QoS Specs/i }).first();
  await expect(qosTab).toBeVisible({ timeout: 15_000 });
  if (await qosTab.getAttribute('aria-selected') !== 'true') await qosTab.click();
  await waitForContrabassListReady(page).catch(() => undefined);
  const row = await findTableRow(page, qosName);
  const rowText = (await row.innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
  detail({ qosRow: rowText.slice(0, 160) });
  await captureStep(page, testInfo, 'INT-CON-041-qos-specs');

  if (/iops/i.test(rowText)) return;
  await openRowAction(page, row, /QoS Specs 관리|Manage QoS/i);
  const dialog = page.locator('.ant-modal, [role="dialog"]').filter({ visible: true }).last();
  await expect(dialog, 'QoS Specs 관리 창').toBeVisible({ timeout: 20_000 });
  await captureStep(page, testInfo, 'INT-CON-041-qos-specs-metadata');
  await dialog.getByRole('button', { name: /^(취소|Cancel)$/i }).last().click();
  await expect(dialog).toBeHidden({ timeout: 15_000 });
}

const FIO_COMMAND = [
  'fio',
  '--filename=/dev/vdb',
  '--direct=1',
  '--bs=4k',
  '--time_based',
  '--runtime=60',
  '--group_reporting',
  '--name=randread',
  '--rw=randread',
  '--numjobs=1',
  '--name=randwrite',
  '--rw=randwrite',
  '--numjobs=1',
].join(' ');

async function runQosFioOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-041 웹콘솔 확인에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
      waitForPrompts: true,
    });
    await runGuestConsoleCommands(consolePage, ['lsblk']);
    await runGuestConsoleCommands(consolePage, [FIO_COMMAND]);
    // fio --runtime=60 완료까지 대기 (명령 제출 직후 헬퍼 기본 대기만으로는 부족)
    await consolePage.waitForTimeout(70_000);
    await captureStep(consolePage, testInfo, 'INT-CON-041-01-fio');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

export async function createQosVolumeResources(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const settings = CINDER_SETTINGS;
  const projectName = TEST_ENV.projectName;
  const volumeGroupName = requireIdsEnv(IDS_KEYS.VOLUME_GROUP_NAME);
  const cinder = new CinderPage(page);
  const stepTotal = 4;
  const volumeTypeName = await step(1, stepTotal, 'Cinder 볼륨 타입 생성', async () => {
    const name = await createTrackedCinderResource(
      IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
      'vt-cinder',
      volumeType => cinder.createMultiAttachVolumeType(volumeType, TEST_ENV.storageBackendName),
    );
    detail({ name, backend: TEST_ENV.storageBackendName });
    return name;
  });
  await step(2, stepTotal, '볼륨 그룹 확인', async () => {
    await cinder.expectPrerequisiteVolumeGroupAvailable(volumeGroupName);
    detail({ volumeGroup: volumeGroupName });
  });

  await step(3, stepTotal, 'QoS 생성 및 볼륨 타입 연결', async () => {
    const qosName = await createTrackedCinderResource(IDS_KEYS.CINDER_QOS_NAME, 'qos',
      name => cinder.createQosSpec(name));
    await cinder.configureQosMetadata(qosName, {
      read_iops_sec: settings.qosIopsLimit,
      write_iops_sec: settings.qosIopsLimit,
    });
    await cinder.associateQosSpec(volumeTypeName, qosName);
    await cinder.expectQosAssociated(volumeTypeName, qosName);
    detail({ name: qosName, volumeType: volumeTypeName, iops: settings.qosIopsLimit });
    // 볼륨 QoS 설정 화면(QoS Specs 탭의 read/write IOPS 값) 증적.
    await captureQosSpecsSetting(page, testInfo, qosName);
  });

  {
    // 네트워크 QoS(034)처럼 실제 적용 결과(fio 실행 화면)를 전체·개별 실행 모두 남긴다(2026-11-17 사용자 요청).
    await step(4, stepTotal, 'QoS 볼륨 연결 및 fio 확인', async () => {
      const instanceName = newCinderResourceName('inst-qos');
      await createReadyInstance(page, IDS_KEYS.CINDER_041_INSTANCE_NAME, { ...presetInstanceOptions(), name: instanceName });

      const volumeName = await createTrackedCinderResource(
        IDS_KEYS.CINDER_041_VOLUME_NAME,
        'vol-qos',
        name => cinder.createVolume(projectName, {
          name,
          volumeTypeName,
          sizeGiB: settings.bootVolumeSizeGiB,
        }),
      );
      await cinder.expectVolumeAvailable(volumeName);
      await cinder.attachVolume(instanceName, volumeName);
      await cinder.expectInstanceAttachedVolumes(instanceName, [
        { name: volumeName, sizeGiB: settings.bootVolumeSizeGiB },
      ]);
      saveIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES, '1');

      await runQosFioOnConsole(page, context, testInfo, instanceName);
      detail({ instance: instanceName, volume: volumeName });
      await captureStep(page, testInfo, 'INT-CON-041-success');
    });
  }
}
