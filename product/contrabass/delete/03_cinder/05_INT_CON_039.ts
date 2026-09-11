import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteMultipleVolumeResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT_CON_039', [
    { key: IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME, kind: 'instance', dependsOn: [IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME] },
    { key: IDS_KEYS.CINDER_DATA_VOLUME_1_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME] },
    { key: IDS_KEYS.CINDER_DATA_VOLUME_2_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME] },
  ]);
}
