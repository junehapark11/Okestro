import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { deleteSwiftBackupResources } from './01_INT_CON_043';

/*
 * 044는 복원 볼륨(vdc)을 원본 인스턴스에 붙이므로 인스턴스를 먼저 지워 연결을 해제한 뒤 볼륨을 지운다.
 * 증분 백업은 상위(전체) 백업보다 먼저 지워야 하며, 목록 위쪽(최신) 행부터 삭제한다.
 */
export async function deleteSwiftIncrementalBackupResources(page: Page, testInfo: TestInfo): Promise<void> {
  await deleteSwiftBackupResources(page, testInfo, {
    tcId: 'INT-CON-044',
    volumeKey: IDS_KEYS.SWIFT_INCR_VOLUME_NAME,
    scheduleKey: IDS_KEYS.SWIFT_INCR_BACKUP_SCHEDULE_NAME,
    resources: [
      ['원본 인스턴스', 'instance', IDS_KEYS.SWIFT_INCR_INSTANCE_NAME],
      ['복원 볼륨', 'volume', IDS_KEYS.SWIFT_INCR_RESTORED_VOLUME_NAME],
      ['연결 볼륨', 'volume', IDS_KEYS.SWIFT_INCR_VOLUME_NAME],
    ],
    // 백업 횟수 5회 설정 기준으로 전체 1개 + 증분 여러 개가 남을 수 있다.
    maxBackups: 10,
  });
}
