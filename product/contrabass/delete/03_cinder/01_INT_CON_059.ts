import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteVolumeImageResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT-CON-059', [
    { key: IDS_KEYS.CINDER_059_INSTANCE_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_059_IMAGE_NAME, kind: 'image', dependsOn: [IDS_KEYS.CINDER_059_INSTANCE_NAME] },
    { key: IDS_KEYS.CINDER_059_SOURCE_VOLUME_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_059_IMAGE_NAME] },
  ]);
}
