import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { findInstanceRow, performInstancePowerAction } from '../../support/nova-instance';

export async function verifyInstancePowerControls(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  await step(1, 5, '인스턴스 ACTIVE 확인', async () => {
    const initial = await findInstanceRow(page, instanceName);
    await expect(initial).toContainText(/ACTIVE|활성/i);
    detail({ instance: instanceName, project: TEST_ENV.projectName });
  });

  await step(2, 5, '인스턴스 종료 확인', () => performInstancePowerAction(
    page,
    instanceName,
    /전원 끄기|종료|Shut\s*down|Stop/i,
    /\/compute\/servers\/[^/]+\/(?:stop|action\/stop)(?:\?|$)/,
    /SHUTOFF|종료|꺼짐/i,
  ));
  await step(3, 5, '인스턴스 시작 확인', () => performInstancePowerAction(
    page,
    instanceName,
    /전원 켜기|시작|Start/i,
    /\/compute\/servers\/[^/]+\/(?:start|action\/start)(?:\?|$)/,
    /ACTIVE|활성/i,
  ));
  await step(4, 5, '소프트 리부트 확인', () => performInstancePowerAction(
    page,
    instanceName,
    /소프트 리부트|Soft Reboot/i,
    /\/compute\/servers\/[^/]+\/(?:reboot\/soft|action\/reboot\/soft)(?:\?|$)/,
    /ACTIVE|활성/i,
  ));
  await step(5, 5, '하드 리부트 확인', async () => {
    await performInstancePowerAction(
      page,
      instanceName,
      /하드 리부트|Hard Reboot/i,
      /\/compute\/servers\/[^/]+\/(?:reboot\/hard|action\/reboot\/hard)(?:\?|$)/,
      /ACTIVE|활성/i,
    );
    await captureStep(page, testInfo, 'INT-CON-029-success');
  });
}
