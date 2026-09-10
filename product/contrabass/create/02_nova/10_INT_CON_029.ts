import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv } from '../../support/env';
import {
  assertContrabassResponse,
  confirmVisibleModal,
  findInstanceRow,
  openRowAction,
  waitForInstanceStatus,
} from '../../utils';

async function runPowerAction(
  page: Page,
  instanceName: string,
  action: RegExp,
  responsePath: RegExp,
  expectedStatus: RegExp,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  await openRowAction(page, row, action);
  const responsePromise = page.waitForResponse(response => (
    ['POST', 'PUT'].includes(response.request().method())
    && responsePath.test(response.url())
  ), { timeout: 45_000 });
  await confirmVisibleModal(page);
  await assertContrabassResponse(await responsePromise, `${instanceName} ${action}`);
  await waitForInstanceStatus(page, instanceName, expectedStatus, 5 * 60_000);
}

export async function verifyInstancePowerControls(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const initial = await findInstanceRow(page, instanceName);
  await expect(initial).toContainText(/ACTIVE|활성/i);

  await runPowerAction(
    page,
    instanceName,
    /전원 끄기|종료|Shut\s*down|Stop/i,
    /\/compute\/servers\/[^/]+\/(?:stop|action\/stop)(?:\?|$)/,
    /SHUTOFF|종료|꺼짐/i,
  );
  await runPowerAction(
    page,
    instanceName,
    /전원 켜기|시작|Start/i,
    /\/compute\/servers\/[^/]+\/(?:start|action\/start)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await runPowerAction(
    page,
    instanceName,
    /소프트 리부트|Soft Reboot/i,
    /\/compute\/servers\/[^/]+\/(?:reboot|action\/reboot)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await runPowerAction(
    page,
    instanceName,
    /하드 리부트|Hard Reboot/i,
    /\/compute\/servers\/[^/]+\/(?:reboot|action\/reboot)(?:\?|$)/,
    /ACTIVE|활성/i,
  );
  await captureStep(page, testInfo, 'INT_CON_029-success');
}
