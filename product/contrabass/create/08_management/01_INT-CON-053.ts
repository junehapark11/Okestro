import type { Page, TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { ManagementPage } from '../../support/management';

export async function inspectSystemStatus(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);

  await managementPage.openSystemInspection();
  const selectedItemCount = await managementPage.selectAllInspectionItems();
  await managementPage.executeInspection(selectedItemCount);
  // 로그 출력 여부만 확인하는 TC라 결과 첫 화면 한 장만 남긴다(전체 스크롤 캡처는 로그가 길어 수십 장이 됨).
  await captureStep(page, testInfo, 'INT-CON-053-results');
}
