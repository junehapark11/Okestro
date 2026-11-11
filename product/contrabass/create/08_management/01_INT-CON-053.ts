import type { Page, TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { ManagementPage } from '../../support/management';

export async function inspectSystemStatus(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const managementPage = new ManagementPage(page);

  const selectedItemCount = await step(1, 2, '점검 항목 전체 선택', async () => {
    await managementPage.openSystemInspection();
    const selectedItemCount = await managementPage.selectAllInspectionItems();
    detail({ items: selectedItemCount });
    return selectedItemCount;
  });
  await step(2, 2, '시스템 점검 실행 및 결과 확인', async () => {
    await managementPage.executeInspection(selectedItemCount);
    // 로그 출력 여부만 확인하는 TC라 결과 첫 화면 한 장만 남긴다(전체 스크롤 캡처는 로그가 길어 수십 장이 됨).
    await captureStep(page, testInfo, 'INT-CON-053-results');
  });
}
