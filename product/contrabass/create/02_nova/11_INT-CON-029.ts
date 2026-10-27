import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import { findInstanceRow, performInstancePowerAction } from '../../support/nova-instance';

export async function verifyInstancePowerControls(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const initial = await findInstanceRow(page, instanceName);
  await expect(initial).toContainText(/ACTIVE|활성/i);

  await performInstancePowerAction(
    page,
    instanceName,
    /전원 끄기|종료|Shut\s*down|Stop/i,
    /\/compute\/servers\/[^/]+\/(?:stop|action\/stop)(?:\?|$)/,
    /SHUTOFF|종료|꺼짐/i,
  );
  await performInstancePowerAction(
    page,
    instanceName,
    /전원 켜기|시작|Start/i,
    /\/compute\/servers\/[^/]+\/(?:start|action\/start)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await performInstancePowerAction(
    page,
    instanceName,
    /소프트 리부트|Soft Reboot/i,
    /\/compute\/servers\/[^/]+\/(?:reboot\/soft|action\/reboot\/soft)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await performInstancePowerAction(
    page,
    instanceName,
    /하드 리부트|Hard Reboot/i,
    /\/compute\/servers\/[^/]+\/(?:reboot\/hard|action\/reboot\/hard)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await captureStep(page, testInfo, 'INT-CON-029-success');
}
