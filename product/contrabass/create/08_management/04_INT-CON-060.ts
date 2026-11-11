import { expect, type Page, type TestInfo } from '@playwright/test';

import { step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';

const SYSTEM_SERVICE_TABS = [
  { name: '서비스', exact: true, shot: '01-서비스' },
  { name: '컴퓨트 서비스', exact: false, shot: '02-컴퓨트서비스' },
  { name: '블록스토리지 서비스', exact: false, shot: '03-블록스토리지서비스' },
  { name: '세그먼트 에이전시', exact: false, shot: '04-세그먼트에이전시' },
] as const;

async function waitForTabContentReady(page: Page, label: string): Promise<void> {
  await expect.poll(
    async () => page.locator('.ant-spin-spinning:visible').count(),
    {
      message: `${label} 로딩이 완료되어야 합니다.`,
      timeout: 60_000,
      intervals: [250, 500, 1_000],
    },
  ).toBe(0);
}

export async function captureSystemServiceTabs(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const total = SYSTEM_SERVICE_TABS.length + 1;
  await step(1, total, '시스템 정보 화면 진입', async () => {
    await page.getByText('settings관리', { exact: true }).filter({ visible: true }).first().click();
    await page.getByRole('menuitem', { name: '시스템 정보' }).click();
  });

  for (const [index, tab] of SYSTEM_SERVICE_TABS.entries()) {
    await step(index + 2, total, `${tab.name} 탭 확인`, async () => {
      const tabLocator = page.getByRole('tab', { name: tab.name, exact: tab.exact });
      await expect(tabLocator).toBeVisible({ timeout: 30_000 });
      await tabLocator.click();
      await expect(tabLocator).toHaveAttribute('aria-selected', 'true');
      await waitForTabContentReady(page, tab.name);
      await captureStep(page, testInfo, `INT-CON-060-${tab.shot}`);
    });
  }
}
