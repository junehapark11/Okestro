import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteSnapshotVolumeResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT-CON-058', [
    { key: IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME, kind: 'volume' },
    { key: IDS_KEYS.CINDER_058_SNAPSHOT_NAME, kind: 'snapshot', dependsOn: [IDS_KEYS.CINDER_058_RESTORED_VOLUME_NAME] },
    { key: IDS_KEYS.CINDER_058_SOURCE_VOLUME_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_058_SNAPSHOT_NAME] },
  ]);
}
