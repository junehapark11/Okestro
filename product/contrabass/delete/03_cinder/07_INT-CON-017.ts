import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteExtendedVolumeResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT-CON-017', [
    { key: IDS_KEYS.CINDER_017_INSTANCE_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_017_VOLUME_NAME, kind: 'volume', dependsOn: [IDS_KEYS.CINDER_017_INSTANCE_NAME] },
  ]);
}
