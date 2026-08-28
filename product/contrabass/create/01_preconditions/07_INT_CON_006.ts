import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  createInternalNetwork,
  createNetworkPort,
  createSubnet,
  switchProject,
} from '../../utils';

function hostInCidr(cidr: string, host: number): string {
  const [address] = cidr.split('/');
  const octets = address.split('.');
  octets[3] = String(host);
  return octets.join('.');
}

export async function createDhcpStaticNetworks(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  await switchProject(page, targetProject);

  const dhcpNetworkName = generateResourceName('net-dhcp');
  const dhcpSubnetName = generateResourceName('snet-dhcp');
  await createInternalNetwork(page, dhcpNetworkName);
  saveIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME, dhcpNetworkName);
  await createSubnet(page, dhcpNetworkName, dhcpSubnetName, {
    cidr: '172.16.0.0/24',
    gatewayIp: '172.16.0.1',
    dhcpEnabled: true,
    allocationPool: { start: '172.16.0.2', end: '172.16.0.200' },
    dnsNameservers: ['8.8.8.8'],
  });
  saveIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME, dhcpSubnetName);

  const staticNetworkName = generateResourceName('net-st');
  const staticSubnetName = generateResourceName('snet-st');
  const staticCidr = '192.168.0.0/24';
  await createInternalNetwork(page, staticNetworkName);
  saveIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME, staticNetworkName);
  await createSubnet(page, staticNetworkName, staticSubnetName, {
    cidr: staticCidr,
    gatewayIp: '192.168.0.1',
    dhcpEnabled: false,
  });
  saveIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME, staticSubnetName);
  saveIdsEnv(IDS_KEYS.SEGMENT_NAME, staticNetworkName);
  saveIdsEnv(IDS_KEYS.SUBNET_NAME, staticSubnetName);
  saveIdsEnv(IDS_KEYS.SUBNET_CIDR, staticCidr);

  for (const [key, name, description, host] of [
    [IDS_KEYS.STATIC_PORT_NAME, generateResourceName('port-st'), 'Playwright STATIC port', 10],
    [IDS_KEYS.ADDITIONAL_PORT_NAME, generateResourceName('port-st2'), 'Playwright additional STATIC port', 11],
  ] as const) {
    await createNetworkPort(page, {
      networkName: staticNetworkName,
      subnetName: staticSubnetName,
      portName: name,
      description,
      securityGroupName: requireIdsEnv(IDS_KEYS.SG_NAME),
      fixedIp: hostInCidr(staticCidr, host),
    });
    saveIdsEnv(key, name);
  }

  await captureStep(page, testInfo, 'INT_CON_006-success');
}
