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
  connectSubnetToRouter,
  fillPlaceholder,
  findTableRow,
  openContrabassList,
  pageCreateSurface,
  submitCreateForm,
  switchProject,
  waitForContrabassReady,
} from '../../utils';

export async function createRouterWithInterfaces(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  await switchProject(page, targetProject);
  const routerName = generateResourceName('rt');
  await page.goto('/contrabass/network/router/create', { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page, targetProject);
  await fillPlaceholder(page, /이름을 입력해 주세요|이름/, routerName);
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/routers(?:\?|$)/.test(url),
    `라우터 ${routerName} 생성`,
  );
  await openContrabassList(page, '/contrabass/network/router', targetProject);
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
  await captureStep(page, testInfo, 'INT_CON_032-success');
}
