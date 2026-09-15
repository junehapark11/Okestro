import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  MANAGEMENT_DIAGRAMS,
  ManagementPage,
} from '../../support/management';

export async function captureInfrastructureDiagrams(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);
  await managementPage.openMonitoring();

  for (const [index, diagram] of MANAGEMENT_DIAGRAMS.entries()) {
    await managementPage.openDiagram(diagram);
    await captureStep(
      page,
      testInfo,
      `INT_CON_055-${String(index + 1).padStart(2, '0')}-${diagram}`,
    );
  }
}
