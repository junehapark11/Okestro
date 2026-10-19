import type { Page, TestInfo } from '@playwright/test';

import { captureScrolledPage } from '../../../../common/utils/screenshot';
import { ManagementPage } from '../../support/management';

export async function inspectSystemStatus(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);

  await managementPage.openSystemInspection();
  const selectedItemCount = await managementPage.selectAllInspectionItems();
  await managementPage.executeInspection(selectedItemCount);
  await captureScrolledPage(
    page,
    testInfo,
    'INT-CON-053-results',
    managementPage.inspectionResults(),
  );
}
