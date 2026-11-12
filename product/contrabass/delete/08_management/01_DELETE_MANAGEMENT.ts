import { type Page } from '@playwright/test';

import {
  detail,
  resource as logResource,
  step,
} from '../../../../common/logging/contrabass-run-log';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteListResource } from '../../support/delete';
import { getIdsEnv, IDS_KEYS, removeIdsEnv, saveIdsEnv } from '../../support/env';
import { ManagementPage } from '../../support/management';

const INSTANCE_PATH = '/contrabass/compute/instance';
const THRESHOLD_ALARM_PATH = '/contrabass/management/threshold-alarm';

export async function deleteManagementResources(page: Page): Promise<void> {
  const instanceName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME);
  const alarmName = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME);
  const alarmCreated = getIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED) === 'true';
  // INT-CON-047 다중 마이그레이션 VM(쉼표 구분). 하나씩 지우고 남은 이름만 ids.env에 다시 적는다.
  const migrationNames = (getIdsEnv(IDS_KEYS.MIGRATION_INSTANCE_NAMES) ?? '')
    .split(',')
    .map(name => name.trim())
    .filter(Boolean);

  if (!instanceName && !alarmName && migrationNames.length === 0) {
    throw new Error('삭제할 Management 자원 이름이 ids.env에 없습니다. Management 생성 시나리오를 먼저 실행하세요.');
  }

  const management = new ManagementPage(page);
  const failures: DeleteFailure[] = [];
  const total = migrationNames.length + (instanceName ? 1 : 0) + (alarmName ? 1 : 0);
  let stepIndex = 0;

  const remainingMigrationNames = [...migrationNames];
  for (const name of migrationNames) {
    stepIndex += 1;
    try {
      await step(stepIndex, total, '다중 마이그레이션 인스턴스 삭제', async () => {
        detail({ name, path: INSTANCE_PATH });
        const deleted = await deleteListResource(page, INSTANCE_PATH, name);
        if (deleted) {
          logResource('DELETED', 'instance', name);
        } else {
          detail({ result: '목록에 없음 — 건너뜀' });
          logResource('SKIPPED', 'instance', name);
        }
      });
      remainingMigrationNames.splice(remainingMigrationNames.indexOf(name), 1);
      if (remainingMigrationNames.length > 0) {
        saveIdsEnv(IDS_KEYS.MIGRATION_INSTANCE_NAMES, remainingMigrationNames.join(','));
      } else {
        removeIdsEnv(IDS_KEYS.MIGRATION_INSTANCE_NAMES);
      }
      console.log(`[Management 삭제] 다중 마이그레이션 인스턴스 삭제 완료: ${name}`);
    } catch (error) {
      failures.push({
        name,
        detail: error instanceof Error ? error.message : String(error),
      });
    }
  }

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
      console.log(`[Management 삭제] 인스턴스 삭제 완료: ${instanceName}`);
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
        console.log(`[Management 삭제] 알람 삭제 완료: ${alarmName}`);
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
