import { expect, type Page, type TestInfo } from '@playwright/test';

import { step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';

/**
 * INT-CON-061 컨트롤러 호스트 백업 정보 확인.
 * 관리 > 호스트 → "컨트롤러" 탭
 *   - "DB 백업" 영역: 스케줄, 백업 대상, 자동 삭제 주기, 백업 스토리지
 *   - "호스트 백업 스케줄" 표: 백업 유형 | 컨트롤러 호스트
 * → 화면 캡처. 조회만 하고 설정은 바꾸지 않는다.
 */
export async function captureControllerHostBackup(page: Page, testInfo: TestInfo): Promise<void> {
  await step(1, 2, '컨트롤러 탭 진입', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.host);
    const controllerTab = page.getByRole('tab', { name: /^컨트롤러$|^Controller$/ }).first();
    await expect(controllerTab).toBeVisible({ timeout: 15_000 });
    await controllerTab.click();
    await expect(controllerTab).toHaveAttribute('aria-selected', 'true');
  });

  await step(2, 2, 'DB 백업 정보 확인', async () => {
    await expect(page.getByText('DB 백업', { exact: true }).first()).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText('호스트 백업 스케줄', { exact: true }).first()).toBeVisible({ timeout: 20_000 });
    await waitForContrabassListReady(page);
    await captureStep(page, testInfo, 'INT-CON-061-controller-backup');
  });
}
