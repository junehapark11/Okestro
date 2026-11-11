import type { Page, TestInfo } from '@playwright/test';

import { step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { ManagementPage } from '../../support/management';

export async function inspectRackConfiguration(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);
  await step(1, 3, '랙 구성도 데이터센터 확인', async () => {
    await managementPage.openMonitoring();
    await managementPage.openDiagram('랙 구성도');
    await captureStep(page, testInfo, 'INT-CON-056-01-데이터센터');
  });

  await step(2, 3, '랙이 가장 많은 데이터센터 선택', async () => {
    await managementPage.selectDataCenterWithMostRacks();
    await captureStep(page, testInfo, 'INT-CON-056-02-랙');
  });

  await step(3, 3, '랙 장비 정보 확인', async () => {
    await managementPage.selectFirstRack();
    await managementPage.expandFirstEquipment();
    await captureStep(page, testInfo, 'INT-CON-056-03-장비정보');
  });
}
