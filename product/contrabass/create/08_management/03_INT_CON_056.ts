import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { ManagementPage } from '../../support/management';

export async function inspectRackConfiguration(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);
  await managementPage.openMonitoring();
  await managementPage.openDiagram('랙 구성도');
  await captureStep(page, testInfo, 'INT_CON_056-01-데이터센터');

  await managementPage.selectDataCenterWithMostRacks();
  await captureStep(page, testInfo, 'INT_CON_056-02-랙');

  await managementPage.selectFirstRack();
  await managementPage.expandFirstEquipment();
  await captureStep(page, testInfo, 'INT_CON_056-03-장비정보');
}
