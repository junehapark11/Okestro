import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  detail,
  resource as logResource,
  step,
} from '../../../../common/log/contrabass-run-log';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
} from '../../support/env';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { ManagementPage } from '../../support/management';
import { deleteListResource } from '../../support/delete';

const INSTANCE_PATH = '/contrabass/compute/instance';
const THRESHOLD_ALARM_PATH = '/contrabass/management/threshold-alarm';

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
  const total = (instanceName ? 1 : 0) + (alarmName ? 1 : 0);
  let stepIndex = 0;

  if (instanceName) {
    stepIndex += 1;
    try {
      await step(stepIndex, total, '임계치 알람 테스트 인스턴스 삭제', async () => {
        detail({ name: instanceName, path: INSTANCE_PATH });
        const deleted = await deleteListResource(page, INSTANCE_PATH, instanceName);
        if (deleted) {
          logResource('DELETED', 'instance', instanceName);
        } else {
          detail({ result: '목록에 없음 — 건너뜀' });
          logResource('SKIPPED', 'instance', instanceName);
        }
      });
      removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
      await captureStep(page, testInfo, 'INT-CON-057-01-인스턴스삭제');
    } catch (error) {
      failures.push({
        name: instanceName,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }

  if (alarmName) {
    stepIndex += 1;
    if (alarmCreated) {
      try {
        await step(stepIndex, total, '임계치 알람 삭제', async () => {
          detail({ name: alarmName, path: THRESHOLD_ALARM_PATH });
          const deleted = await management.deleteThresholdAlarm(alarmName);
          if (deleted) {
            logResource('DELETED', 'threshold_alarm', alarmName);
          } else {
            detail({ result: '목록에 없음 — 건너뜀' });
            logResource('SKIPPED', 'threshold_alarm', alarmName);
          }
        });
        await captureStep(page, testInfo, 'INT-CON-057-02-알람삭제');
      } catch (error) {
        failures.push({
          name: alarmName,
          detail: error instanceof Error ? error.message : String(error),
        });
      }
    } else {
      try {
        await step(stepIndex, total, '임계치 알람 삭제', async () => {
          detail({
            name: alarmName,
            path: THRESHOLD_ALARM_PATH,
            result: '기존 알람 재사용 — 삭제하지 않음',
          });
          logResource('SKIPPED', 'threshold_alarm', alarmName);
        });
      } catch (error) {
        failures.push({
          name: alarmName,
          detail: error instanceof Error ? error.message : String(error),
        });
      }
    }
  }

  if (!failures.length) {
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
    removeIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED);
  }

  if (failures.length) {
    throw deleteFailuresError(failures);
  }
}
