import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { findTableRow } from '../../ui/table';
import { openInstanceListByMenu } from '../../support/nova-instance';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { verifyRouterIpRangeConnections } from '../../support/network';

const DHCP_GATEWAY_IP = '172.16.0.1';
const STATIC_GATEWAY_IP = '192.168.0.1';

function ipv4Addresses(text: string): string[] {
  return text.match(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g) ?? [];
}

async function findInstanceIp(
  page: Page,
  instanceName: string,
  expectedPrefix: string,
): Promise<{ ip: string; row: Locator }> {
  await openInstanceListByMenu(page);
  const row = await findTableRow(page, instanceName);
  const rowText = await row.innerText();
  const ip = ipv4Addresses(rowText).find(address => address.startsWith(expectedPrefix));
  if (!ip) {
    throw new Error(
      `인스턴스 "${instanceName}"에서 ${expectedPrefix} 대역 IP를 확인하지 못했습니다: ${rowText.replace(/\s+/g, ' ').trim()}`,
    );
  }
  return { ip, row };
}

export async function verifyInterSegmentConnectivity(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-032 실행에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const routerName = requireIdsEnv(IDS_KEYS.ROUTER_NAME);
  const staticSubnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  const dhcpSubnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const staticInstanceName = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  const nonstopInstanceName = requireIdsEnv(IDS_KEYS.NONSTOP_INSTANCE_NAME);

  await verifyRouterIpRangeConnections(page, routerName, [
    { subnetName: staticSubnetName, ipAddress: STATIC_GATEWAY_IP },
    { subnetName: dhcpSubnetName, ipAddress: DHCP_GATEWAY_IP },
  ]);
  await captureStep(page, testInfo, 'INT-CON-032-router-ip-ranges');

  const staticInstance = await findInstanceIp(page, staticInstanceName, '192.');
  const savedStaticIp = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP);
  expect(
    staticInstance.ip,
    `STATIC 인스턴스 IP가 ids.env의 값과 일치해야 합니다: ${savedStaticIp}`,
  ).toBe(savedStaticIp);
  await captureStep(page, testInfo, 'INT-CON-032-static-instance-ip');

  const nonstopInstance = await findInstanceIp(page, nonstopInstanceName, '172.');
  await captureStep(page, testInfo, 'INT-CON-032-nonstop-instance-ip');

  const currentStaticInstance = await findInstanceIp(page, staticInstanceName, '192.');
  const consolePage = await openInstanceWebConsole(
    page,
    context,
    staticInstanceName,
    currentStaticInstance.row,
  );
  try {
    await loginGuestConsole(
      consolePage,
      TEST_ENV.guestUsername,
      TEST_ENV.guestPassword,
    );

    await runGuestConsoleCommands(consolePage, ['ip a']);
    await captureStep(consolePage, testInfo, 'INT-CON-032-static-ip-a');

    await runGuestConsoleCommands(consolePage, [
      `ping -c 4 -W 2 ${DHCP_GATEWAY_IP}`,
    ]);
    await consolePage.waitForTimeout(10_000);
    await captureStep(consolePage, testInfo, 'INT-CON-032-gateway-ping');

    await runGuestConsoleCommands(consolePage, [
      `ping -c 4 -W 2 ${nonstopInstance.ip}`,
    ]);
    await consolePage.waitForTimeout(10_000);
    await captureStep(consolePage, testInfo, 'INT-CON-032-success');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}
