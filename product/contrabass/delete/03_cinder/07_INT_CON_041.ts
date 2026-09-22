import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteQosVolumeTypeResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT_CON_041', [
    { key: IDS_KEYS.CINDER_QOS_NAME, kind: 'qos' },
    { key: IDS_KEYS.CINDER_VOLUME_TYPE_NAME, kind: 'volumeType', dependsOn: [IDS_KEYS.CINDER_QOS_NAME] },
  ]);
}
