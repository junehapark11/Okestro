import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import { createdResource, detail, step } from '../../../../common/logging/contrabass-run-log';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import {
  clickListCreate,
  fillPlaceholder,
  pageCreateSurface,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';
import { addRouterStaticRoute, connectSubnetToRouter } from '../../support/network';

function hostInCidr(cidr: string, host: number): string {
  const [address] = cidr.split('/');
  const octets = address.split('.');
  if (octets.length !== 4) throw new Error(`STATIC 서브넷 CIDR이 올바르지 않습니다: ${cidr}`);
  octets[3] = String(host);
  return octets.join('.');
}

export async function createRouterWithInterfaces(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = TEST_ENV.projectName;
  const routerName = generateResourceName('rt');
  await step(1, 4, '라우터 생성', async () => {
  await openContrabassMenuList(page, CONTRABASS_MENU.router, targetProject);
  await clickListCreate(page);
  const surface = await waitForCreateSurface(page, /라우터 생성|Create Router/i);
  await fillPlaceholder(surface, /이름을 입력해 주세요|이름/, routerName);
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/routers(?:\?|$)/.test(url),
    `라우터 ${routerName} 생성`,
  );
  await page.waitForURL(
    url => url.pathname.replace(/\/$/, '') === CONTRABASS_MENU.router.pathPrefix,
    { timeout: 25_000 },
  );
  await waitForContrabassListReady(page);
  await findTableRow(page, routerName);
  saveIdsEnv(IDS_KEYS.ROUTER_NAME, routerName);
  createdResource(IDS_KEYS.ROUTER_NAME, routerName);
  detail({ name: routerName, project: targetProject });
  });
  await step(2, 4, 'DHCP 서브넷 연결', async () => {
  await connectSubnetToRouter(
    page,
    routerName,
    requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME),
  );
  detail({ subnet: requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME) });
  });
  await step(3, 4, 'STATIC 서브넷 연결', async () => {
  await connectSubnetToRouter(
    page,
    routerName,
    requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME),
    requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME),
  );
  detail({ subnet: requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME) });
  });
  await step(4, 4, '정적 라우트 추가', async () => {
  await addRouterStaticRoute(
    page,
    routerName,
    hostInCidr(requireIdsEnv(IDS_KEYS.SUBNET_CIDR), 20),
  );
  detail({ nexthop: hostInCidr(requireIdsEnv(IDS_KEYS.SUBNET_CIDR), 20) });
  await captureStep(page, testInfo, 'INT-CON-032-success');
  });
}
