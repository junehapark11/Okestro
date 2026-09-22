import type { Page, TestInfo } from '@playwright/test';
import { IDS_KEYS } from '../../support/env';
import { cleanupCinderResources } from './cleanup';

export async function deleteRootSnapshotResources(page: Page, testInfo: TestInfo): Promise<void> {
  await cleanupCinderResources(page, testInfo, 'INT_CON_040', [
    { key: IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME, kind: 'instance' },
    { key: IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME, kind: 'snapshot', dependsOn: [IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME] },
  ]);
}
