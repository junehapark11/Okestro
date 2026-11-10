import {
  expect,
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { findInstanceRow } from '../../support/nova-instance';
import { openInstanceWebConsole } from '../../support/console';

/**
 * INT-CON-019 인스턴스 웹콘솔 접근 확인.
 * 인스턴스 행 작업 "웹 콘솔" → 콘솔 창에 게스트 login/셸 프롬프트가 뜨면 성공으로 보고 캡처한다(로그인·명령 실행 안 함).
 */
export async function verifyInstanceWebConsoleAccess(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);

  const row = await step(1, 2, '인스턴스 ACTIVE 확인', async () => {
    const instanceRow = await findInstanceRow(page, instanceName);
    await expect(instanceRow).toContainText(/ACTIVE|활성/i);
    await expect(instanceRow).toContainText(/RUNNING|실행|가동/i);
    detail({ instance: instanceName, project: TEST_ENV.projectName });
    await captureStep(page, testInfo, 'INT-CON-019-instance');
    return instanceRow;
  });

  await step(2, 2, '웹콘솔 프롬프트 확인', async () => {
    // openInstanceWebConsole이 noVNC 화면(canvas)과 게스트 login/셸 프롬프트가 뜰 때까지 기다린다.
    // 상단 "Connected to QEMU" 표시줄은 환경(noVNC 버전)에 따라 없어서 판정에 쓰지 않는다.
    const consolePage = await openInstanceWebConsole(page, context, instanceName, row);
    try {
      await expect(consolePage.locator('canvas, #noVNC_canvas').first()).toBeVisible({ timeout: 30_000 });
      detail({ url: new URL(consolePage.url()).origin });
      await captureStep(consolePage, testInfo, 'INT-CON-019-success');
    } finally {
      await consolePage.close().catch(() => undefined);
      await page.bringToFront().catch(() => undefined);
    }
  });
}
