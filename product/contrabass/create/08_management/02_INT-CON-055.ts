import type { Page, TestInfo } from '@playwright/test';

import { step } from '../../../../common/logging/contrabass-run-log';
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
  const total = MANAGEMENT_DIAGRAMS.length + 1;
  await step(1, total, '모니터링 화면 진입', async () => {
    await managementPage.openMonitoring();
  });

  for (const [index, diagram] of MANAGEMENT_DIAGRAMS.entries()) {
    await step(index + 2, total, `${diagram} 확인`, async () => {
      await managementPage.openDiagram(diagram);
      await captureStep(
        page,
        testInfo,
        `INT-CON-055-${String(index + 1).padStart(2, '0')}-${diagram}`,
      );
    });
  }
}
