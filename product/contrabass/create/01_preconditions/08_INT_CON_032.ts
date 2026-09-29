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
  CONTRABASS_MENU,
  clickListCreate,
  addRouterStaticRoute,
  connectSubnetToRouter,
  fillPlaceholder,
  findTableRow,
  openContrabassMenuList,
  pageCreateSurface,
  submitCreateForm,
  switchProject,
  waitForContrabassListReady,
  waitForCreateSurface,
} from '../../utils';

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
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  await switchProject(page, targetProject);
  const routerName = generateResourceName('rt');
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
  await connectSubnetToRouter(
    page,
    routerName,
    requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME),
  );
  await connectSubnetToRouter(
    page,
    routerName,
    requireIdsEnv(IDS_KEYS.STATIC_NETWORK_NAME),
    requireIdsEnv(IDS_KEYS.STATIC_SUBNET_NAME),
  );
  await addRouterStaticRoute(
    page,
    routerName,
    hostInCidr(requireIdsEnv(IDS_KEYS.SUBNET_CIDR), 20),
  );
  await captureStep(page, testInfo, 'INT_CON_032-success');
}
