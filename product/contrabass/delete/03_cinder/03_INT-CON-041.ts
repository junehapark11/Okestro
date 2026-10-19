import type { Page, TestInfo } from '@playwright/test';
import { getIdsEnv, IDS_KEYS, removeIdsEnv } from '../../support/env';
import { cleanupCinderResources, type CinderCleanupTarget } from './cleanup';

export async function deleteQosVolumeTypeResources(page: Page, testInfo: TestInfo): Promise<void> {
  const targets: CinderCleanupTarget[] = [];
  // 041 개별 실행에서 만든 인스턴스·볼륨만 여기서 정리한다.
  if (getIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES) === '1') {
    targets.push(
      { key: IDS_KEYS.CINDER_041_INSTANCE_NAME, kind: 'instance' },
      {
        key: IDS_KEYS.CINDER_041_VOLUME_NAME,
        kind: 'volume',
        dependsOn: [IDS_KEYS.CINDER_041_INSTANCE_NAME],
      },
    );
  }
  targets.push(
    {
      key: IDS_KEYS.CINDER_QOS_NAME,
      kind: 'qos',
      dependsOn: [IDS_KEYS.CINDER_041_VOLUME_NAME],
    },
    {
      key: IDS_KEYS.CINDER_VOLUME_TYPE_NAME,
      kind: 'volumeType',
      dependsOn: [IDS_KEYS.CINDER_QOS_NAME, IDS_KEYS.CINDER_041_VOLUME_NAME],
    },
  );
  await cleanupCinderResources(page, testInfo, 'INT-CON-041', targets);
  removeIdsEnv(IDS_KEYS.CINDER_041_OWNED_RESOURCES);
}
