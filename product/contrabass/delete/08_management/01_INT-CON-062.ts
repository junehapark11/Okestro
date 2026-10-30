import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
} from '../../support/env';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { ManagementPage } from '../../support/management';
import { deleteListResource } from '../../support/delete';

export async function deleteThresholdAlarmResources(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
  const alarmName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
  const alarmCreated = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED) === 'true';

  if (!instanceName && !alarmName) {
    throw new Error(
      '삭제할 INT-CON-062 자원이 ids.env에 없습니다. create/08_management/05_INT-CON-062를 먼저 실행하세요.',
    );
  }

  const management = new ManagementPage(page);
  const failures: DeleteFailure[] = [];

  if (instanceName) {
    try {
      await deleteListResource(page, '/contrabass/compute/instance', instanceName);
      removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
      await captureStep(page, testInfo, 'INT-CON-057-01-인스턴스삭제');
    } catch (error) {
      failures.push({
        name: instanceName,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }

  if (alarmName && alarmCreated) {
    try {
      await management.deleteThresholdAlarm(alarmName);
      await captureStep(page, testInfo, 'INT-CON-057-02-알람삭제');
    } catch (error) {
      failures.push({
        name: alarmName,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  } else if (alarmName) {
    console.log(
      `[INT-CON-062] 기존 임계치 알람 "${alarmName}"은 재사용 정책이므로 삭제하지 않습니다.`,
    );
  }

  if (!failures.length) {
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED);
  }

  if (failures.length) {
    throw deleteFailuresError(failures);
  }
}
