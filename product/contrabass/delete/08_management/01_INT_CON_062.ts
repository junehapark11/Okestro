import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
  requireIdsEnv,
} from '../../support/env';
import { ManagementPage } from '../../support/management';
import { deleteListResource, switchProject } from '../../utils';

export async function deleteThresholdAlarmResources(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const instanceName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
  const alarmName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
  const alarmCreated = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED) === 'true';

  if (!instanceName && !alarmName) {
    throw new Error(
      '삭제할 INT_CON_062 자원이 ids.env에 없습니다. create/08_management/05_INT_CON_062를 먼저 실행하세요.',
    );
  }

  await switchProject(page, projectName);
  const management = new ManagementPage(page);
  const failures: string[] = [];

  if (instanceName) {
    try {
      await deleteListResource(page, '/contrabass/compute/instance', instanceName);
      removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
      await captureStep(page, testInfo, 'INT_CON_062-01-인스턴스삭제');
    } catch (error) {
      failures.push(
        `인스턴스 "${instanceName}": ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }

  if (alarmName && alarmCreated) {
    try {
      await management.deleteThresholdAlarm(alarmName);
      await captureStep(page, testInfo, 'INT_CON_062-02-알람삭제');
    } catch (error) {
      failures.push(
        `임계치 알람 "${alarmName}": ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  } else if (alarmName) {
    console.log(
      `[INT_CON_062] 기존 임계치 알람 "${alarmName}"은 재사용 정책이므로 삭제하지 않습니다.`,
    );
  }

  if (!failures.length) {
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED);
  }

  if (failures.length) {
    throw new Error(
      `INT_CON_062 삭제 ${failures.length}건이 실패했습니다. 실패한 자원 키는 ids.env에 유지됩니다.\n- ${failures.join('\n- ')}`,
    );
  }
}
