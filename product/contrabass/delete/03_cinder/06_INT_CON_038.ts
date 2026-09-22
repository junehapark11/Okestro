import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteMultiAttachResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT_CON_038', [
    { key: IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_MULTI_VOLUME_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_MULTI_INSTANCE_1_NAME, IDS_KEYS.CINDER_MULTI_INSTANCE_2_NAME] },
    { key: IDS_KEYS.CINDER_MULTI_VOLUME_TYPE_NAME, kind: 'volumeType', dependsOn: [IDS_KEYS.CINDER_MULTI_VOLUME_NAME] },
  ]);
}
