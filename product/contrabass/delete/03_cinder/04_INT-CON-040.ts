import type { Page, TestInfo } from '@playwright/test';
import { getIdsEnv, IDS_KEYS, removeIdsEnv } from '../../support/env';
import { cleanupCinderResources, type CinderCleanupTarget } from './cleanup';

export async function deleteRootSnapshotResources(page: Page, testInfo: TestInfo): Promise<void> {
  const targets: CinderCleanupTarget[] = [
    { key: IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME, kind: 'instance' },
    {
      key: IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME,
      kind: 'snapshot',
      dependsOn: [IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME],
    },
  ];
  // 040 개별 실행에서 만든 소스 인스턴스만 여기서 정리한다 (스위트는 039 delete 담당).
  if (getIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE) === '1') {
    targets.push({
      key: IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME,
      kind: 'instance',
      dependsOn: [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME],
    });
  }
  await cleanupCinderResources(page, testInfo, 'INT-CON-040', targets);
  removeIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE);
}
