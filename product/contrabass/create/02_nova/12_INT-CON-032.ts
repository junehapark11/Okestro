import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/log/contrabass-run-log';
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
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error('INT-CON-032 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const routerName = requireIdsEnv(IDS_KEYS.ROUTER_NAME);
  const staticSubnetName = requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME);
  const dhcpSubnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const staticInstanceName = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_NAME);
  const nonstopInstanceName = requireIdsEnv(IDS_KEYS.NONSTOP_INSTANCE_NAME);

  await step(1, 7, '라우터 IP 대역 연결 확인', async () => {
    await verifyRouterIpRangeConnections(page, routerName, [
      { subnetName: staticSubnetName, ipAddress: STATIC_GATEWAY_IP },
      { subnetName: dhcpSubnetName, ipAddress: DHCP_GATEWAY_IP },
    ]);
    detail({ router: routerName, project: TEST_ENV.projectName });
    await captureStep(page, testInfo, 'INT-CON-032-router-ip-ranges');
  });

  const nonstopInstance = await step(2, 7, '인스턴스 IP 확인', async () => {
    const staticInstance = await findInstanceIp(page, staticInstanceName, '192.');
    const savedStaticIp = requireIdsEnv(IDS_KEYS.MANUAL_INSTANCE_IP);
    expect(
      staticInstance.ip,
      `STATIC 인스턴스 IP가 ids.env의 값과 일치해야 합니다: ${savedStaticIp}`,
    ).toBe(savedStaticIp);
    await captureStep(page, testInfo, 'INT-CON-032-static-instance-ip');

    const nonstop = await findInstanceIp(page, nonstopInstanceName, '172.');
    await captureStep(page, testInfo, 'INT-CON-032-nonstop-instance-ip');
    detail({ static: staticInstance.ip, nonstop: nonstop.ip });
    return nonstop;
  });

  const consolePage = await step(3, 7, 'STATIC 인스턴스 웹콘솔 진입', async () => {
    const currentStaticInstance = await findInstanceIp(page, staticInstanceName, '192.');
    detail({ instance: staticInstanceName });
    return openInstanceWebConsole(
      page,
      context,
      staticInstanceName,
      currentStaticInstance.row,
    );
  });
  try {
    await step(4, 7, '게스트 로그인', () => (
      loginGuestConsole(consolePage, guestUsername, guestPassword)
    ));

    await step(5, 7, '인스턴스 IP 주소 확인', async () => {
      await runGuestConsoleCommands(consolePage, ['ip a']);
      await captureStep(consolePage, testInfo, 'INT-CON-032-static-ip-a');
    });

    await step(6, 7, '게이트웨이 ping 확인', async () => {
      detail({ target: DHCP_GATEWAY_IP });
      await runGuestConsoleCommands(consolePage, [
        `ping -c 4 -W 2 ${DHCP_GATEWAY_IP}`,
      ]);
      await consolePage.waitForTimeout(10_000);
      await captureStep(consolePage, testInfo, 'INT-CON-032-gateway-ping');
    });

    await step(7, 7, '이기종 세그먼트 인스턴스 ping 확인', async () => {
      detail({ target: nonstopInstance.ip });
      await runGuestConsoleCommands(consolePage, [
        `ping -c 4 -W 2 ${nonstopInstance.ip}`,
      ]);
      await consolePage.waitForTimeout(10_000);
      await captureStep(consolePage, testInfo, 'INT-CON-032-success');
    });
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}
