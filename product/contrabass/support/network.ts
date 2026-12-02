import { expect, type Locator, type Page } from '@playwright/test';
import {
  assertContrabassResponse,
  waitForContrabassReady,
  waitForContrabassListReady,
} from '../ui/screen';
import { CONTRABASS_MENU, isContrabassListPath, openContrabassMenuList } from '../ui/menu';
import {
  findTableRow,
  openParentDetailTab,
  clearSearch,
  selectDetailTab,
} from '../ui/table';
import {
  selectByLabel,
  fillPlaceholder,
  clickListCreate,
  waitForCreateSurface,
  clickCreateSubmitInSurface,
  submitCreateForm,
  pageCreateSurface,
} from '../ui/form';
import { waitForContrabassReads } from './api-activity';
import { openDeleteModal, confirmDelete, deleteRow } from './delete';

const ROUTER_IP_TAB = /IP 대역|IP Range|인터페이스|Interface/;
const ROUTER_HA_PORT = /^HA\s*port\b/i;
const ROUTER_HA_SUBNET = /^HA\s*subnet\b/i;

async function openRouterIpRangeTab(
  page: Page,
  routerName: string,
  forceReopen = false,
): Promise<boolean> {
  if (!await openParentDetailTab(
    page,
    CONTRABASS_MENU.router.pathPrefix,
    routerName,
    ROUTER_IP_TAB,
    forceReopen,
  )) {
    return false;
  }
  await clearSearch(page);
  await expect(page.getByRole('button', { name: /IP 대역 추가|Add IP/ }).first()).toBeVisible({ timeout: 15_000 });
  await expect.poll(async () => {
    const text = await routerIpRangePanel(page).innerText().catch(() => '');
    return /HA\s*subnet|gw-snet-/i.test(text);
  }, { timeout: 20_000 }).toBe(true);
  return true;
}

function routerIpRangePanel(page: Page): Locator {
  return page.getByRole('tabpanel', { name: /IP 대역|IP Range/ }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').filter({
      has: page.getByRole('button', { name: /IP 대역 추가|Add IP/ }),
    }));
}

function routerIpRangeRows(page: Page): Locator {
  return routerIpRangePanel(page).locator('tbody tr:not(.ant-table-placeholder)');
}

/** 라우터 상세의 IP 대역 탭에서 기대한 서브넷과 인터페이스 IP 연결을 확인한다. */
export async function verifyRouterIpRangeConnections(
  page: Page,
  routerName: string,
  connections: readonly { subnetName: string; ipAddress: string }[],
): Promise<void> {
  if (!await openRouterIpRangeTab(page, routerName)) {
    throw new Error(`라우터 "${routerName}"의 IP 대역 탭을 열지 못했습니다.`);
  }

  const rows = routerIpRangeRows(page);
  for (const connection of connections) {
    const row = rows.filter({ hasText: connection.subnetName }).first();
    await expect(row).toBeVisible({ timeout: 20_000 });
    await expect(row).toContainText(connection.ipAddress);
  }
}

function routerNonHaInterfaceRows(page: Page): Locator {
  return routerIpRangeRows(page)
    .filter({ hasNotText: /HA\s*port/i })
    .filter({ hasNotText: /HA\s*subnet/i });
}

async function routerIpRangeCellTexts(row: Locator): Promise<string[]> {
  const cells = row.locator('td');
  const texts: string[] = [];
  for (let index = 0; index < await cells.count(); index += 1) {
    const text = (await cells.nth(index).innerText()).trim().split('\n')[0]?.trim() ?? '';
    if (text) texts.push(text);
  }
  return texts;
}

async function routerIpRangeSubnet(row: Locator): Promise<string | undefined> {
  return (await routerIpRangeCellTexts(row)).find(text => (
    ROUTER_HA_SUBNET.test(text) || /snet-/i.test(text)
  ));
}

async function isRouterHaInterfaceRow(row: Locator): Promise<boolean> {
  const cells = await routerIpRangeCellTexts(row);
  return cells.some(text => ROUTER_HA_PORT.test(text) || ROUTER_HA_SUBNET.test(text));
}

async function findDetachableRouterInterface(page: Page): Promise<{ row: Locator; subnetName: string } | undefined> {
  const rows = routerNonHaInterfaceRows(page);
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    if (!await row.isVisible().catch(() => false)) continue;
    if (await isRouterHaInterfaceRow(row)) continue;
    const subnetName = await routerIpRangeSubnet(row);
    if (!subnetName || ROUTER_HA_SUBNET.test(subnetName)) continue;
    return { row, subnetName };
  }
}

async function routerIpRangeRowSummary(page: Page): Promise<string> {
  const rows = routerIpRangeRows(page);
  const labels: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const subnet = await routerIpRangeSubnet(rows.nth(index));
    if (subnet) labels.push(subnet);
  }
  return labels.join(', ') || '(서브넷 없음)';
}

/** 라우터 IP 대역 탭을 연 채로 비HA 서브넷을 차례로 해제한다. */
export async function detachRouterNonHaInterfaces(page: Page, routerName: string): Promise<void> {
  if (!await openRouterIpRangeTab(page, routerName)) return;
  for (let attempt = 0; attempt < 20; attempt += 1) {
    const target = await findDetachableRouterInterface(page);
    if (!target) {
      const summary = await routerIpRangeRowSummary(page);
      if (/gw-snet-/i.test(summary)) {
        throw new Error(`[삭제] 라우터 "${routerName}"에 비HA 서브넷이 남아 있는데 해제하지 못했습니다: ${summary}`);
      }
      if (summary === '(서브넷 없음)') {
        throw new Error(`[삭제] 라우터 "${routerName}" IP 대역 탭에서 서브넷을 읽지 못했습니다.`);
      }
      return;
    }

    await deleteRow(page, target.row, target.subnetName, { continueWhenRowGone: true });
  }
  throw new Error(`[삭제] 라우터 "${routerName}" 비HA IP 대역 해제가 끝나지 않았습니다.`);
}

export type SubnetConfiguration = {
  cidr: string;
  gatewayIp: string;
  dhcpEnabled: boolean;
  allocationPool?: { start: string; end: string };
  dnsNameservers?: string[];
};

export type NetworkPortConfiguration = {
  networkName: string;
  subnetName: string;
  portName: string;
  description: string;
  securityGroupName?: string;
  /** DHCP가 꺼진 STATIC 서브넷은 기획서 CONT-05_01_14의 '사용자 지정' + 고정 IP가 필요하다. */
  fixedIp?: string;
};

async function setCheckbox(
  page: Page,
  value: string,
  targetChecked: boolean,
): Promise<void> {
  const checkbox = page.locator(`input[type="checkbox"][value="${value}"]`);
  if ((await checkbox.isChecked().catch(() => false)) !== targetChecked) {
    await checkbox.click({ force: true });
  }
}

export async function createInternalNetwork(
  page: Page,
  networkName: string,
): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.segment);
  await clickListCreate(page);
  await waitForContrabassReady(page);
  const projectRadio = page.locator('input[type="radio"][value="project"]');
  await expect(projectRadio).toBeVisible({ timeout: 20_000 });
  await projectRadio.check();
  await expect(projectRadio).toBeChecked();

  await page.locator('#name').fill(networkName);
  const mtuInput = page.locator('#mtu');
  if (await mtuInput.count()) await mtuInput.fill('1450');
  await setCheckbox(page, 'shared', true);
  await setCheckbox(page, 'routerExternal', false);
  await setCheckbox(page, 'portSecurityEnabled', true);
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/networks(?:\?|$)/.test(url),
    `세그먼트 ${networkName} 생성`,
  );

  await page.waitForURL(url => isContrabassListPath(url.pathname, CONTRABASS_MENU.segment.pathPrefix), {
    timeout: 25_000,
  });
  await waitForContrabassListReady(page);
  await findTableRow(page, networkName);
}

async function setToggle(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  enabled: boolean,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item, .ant-row').filter({ hasText: label }).first();
  await expect(item).toBeVisible({ timeout: 10_000 });
  const switchControl = item.getByRole('switch').first();
  const control = (await switchControl.count()) > 0
    ? switchControl
    : item.locator('input[type="checkbox"]').first();
  await expect(control).toBeVisible({ timeout: 10_000 });
  const checked = (await control.getAttribute('aria-checked')) === 'true'
    || await control.isChecked().catch(() => false);
  if (checked !== enabled) await control.click();
}

async function fillFormValue(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  value: string,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
  const input = item.locator('input').first();
  await expect(input).toBeVisible({ timeout: 10_000 });
  await input.fill(value);
}

function isNetworkDetailPath(pathname: string): boolean {
  return /\/contrabass\/network\/network\/[^/]+\/?$/.test(pathname);
}

async function openNetworkDetail(page: Page, networkName: string): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (isNetworkDetailPath(pathname)) {
    const heading = page.getByRole('heading', { name: networkName, exact: true }).first()
      .or(page.getByText(networkName, { exact: true }).first());
    if (await heading.isVisible().catch(() => false)) {
      return;
    }
  }

  await openContrabassMenuList(page, CONTRABASS_MENU.segment);
  const networkRow = await findTableRow(page, networkName);
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/network\/[^/?]+(?:\?.*)?$/),
    networkRow.getByRole('link', { name: networkName, exact: true }).click(),
  ]);
}

export async function createSubnet(
  page: Page,
  networkName: string,
  subnetName: string,
  configuration: SubnetConfiguration,
): Promise<void> {
  await openNetworkDetail(page, networkName);

  const subnetTab = page.getByRole('tab', { name: /서브넷|Subnet/, exact: true });
  const subnetPanel = await selectDetailTab(page, subnetTab, /서브넷|Subnet/);
  const createButton = subnetPanel.getByRole('button', { name: /생성|Create|Add/ }).first();
  await expect(createButton).toBeEnabled();
  await createButton.click();

  const form = await waitForCreateSurface(page, /서브넷 생성|Create Subnet/);
  const nameInput = form.locator('#name, #subnetName, input[placeholder*="서브넷"], input[placeholder*="이름"]').first();
  await expect(nameInput).toBeVisible({ timeout: 10_000 });
  await nameInput.fill(subnetName);
  const cidrInput = form.locator('#cidr, input[placeholder*="CIDR"], input[placeholder*="192."], input[placeholder*="172."]').first();
  await expect(cidrInput).toBeVisible({ timeout: 10_000 });
  await cidrInput.fill(configuration.cidr);
  await setToggle(form, /게이트웨이/, true);
  await fillFormValue(form, /게이트웨이 IP|Gateway IP/, configuration.gatewayIp);
  await setToggle(form, /DHCP/, configuration.dhcpEnabled);

  if (configuration.dhcpEnabled) {
    if (!configuration.allocationPool || !configuration.dnsNameservers?.length) {
      throw new Error(`DHCP 서브넷 ${subnetName}에 할당 풀과 DNS 설정이 필요합니다.`);
    }
    const allocationPool = form.locator('.ant-form-item, .form-item').filter({ hasText: /할당 풀|Allocation Pool/ }).first();
    await expect(allocationPool).toBeVisible({ timeout: 10_000 });
    const poolInput = form.getByPlaceholder('IP, IP 형식을 입력해 주세요.', { exact: true });
    await expect(poolInput).toBeVisible({ timeout: 10_000 });
    await poolInput.fill(`${configuration.allocationPool.start},${configuration.allocationPool.end}`);

    const dns = form.locator('.ant-form-item, .form-item').filter({ hasText: /DNS/ }).first();
    await expect(dns).toBeVisible({ timeout: 10_000 });
    const dnsInput = form.getByPlaceholder('DNS를 입력해 주세요.', { exact: true });
    await expect(dnsInput).toBeVisible({ timeout: 10_000 });
    await dnsInput.fill(configuration.dnsNameservers[0]);
  }
  // 서브넷 생성은 모달이 아닌 페이지 하단 고정 버튼으로 제출된다.
  // DNS 입력 포커스를 해제한 뒤 버튼이 실제로 동작 가능한 위치에 있는지 확인한다.
  await page.keyboard.press('Tab');
  // 조회 대기를 응답 감시보다 먼저 한 번만 끝낸다(POST 응답 제한 시간 보호).
  await waitForContrabassReads(page);
  const subnetResponsePromise = page.waitForResponse(response => response.request().method() === 'POST'
    && /\/network\/subnets(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  await clickCreateSubmitInSurface(form, { waitForReads: false });
  await assertContrabassResponse(await subnetResponsePromise, `서브넷 ${subnetName} 생성`);
  // 생성 완료 후 상세 화면은 기본 탭으로 복귀하므로 서브넷 탭을 다시 연다.
  const updatedSubnetPanel = page.getByRole('tabpanel', { name: /서브넷|Subnet/ });
  const subnetRow = updatedSubnetPanel.locator('tbody tr').filter({ hasText: subnetName });
  await expect.poll(async () => {
    if (await subnetTab.getAttribute('aria-selected') !== 'true') {
      await subnetTab.click();
    }
    return subnetRow.count();
  }, { timeout: 20_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}

function isRouterDetailPath(pathname: string): boolean {
  return /\/contrabass\/network\/router\/[^/]+\/?$/.test(pathname);
}

async function openRouterDetail(page: Page, routerName: string): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (isRouterDetailPath(pathname)) {
    const heading = page.getByRole('heading', { name: routerName, exact: true }).first()
      .or(page.getByText(routerName, { exact: true }).first());
    if (await heading.isVisible().catch(() => false)) {
      return;
    }
  }

  await openContrabassMenuList(page, CONTRABASS_MENU.router);
  const routerRow = await findTableRow(page, routerName);
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/),
    routerRow.getByRole('link', { name: routerName, exact: true }).click(),
  ]);
}

export async function connectSubnetToRouter(
  page: Page,
  routerName: string,
  networkName: string,
  subnetName: string,
): Promise<void> {
  await openRouterDetail(page, routerName);

  const ipRangeTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await ipRangeTab.click();
  const panel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  const addButton = panel.getByRole('button', { name: /IP 대역 추가|대역 추가|추가|Add/ }).first();
  const [, networksResponse] = await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+\/ip-range-add(?:\?.*)?$/),
    page.waitForResponse(response => response.request().method() === 'GET'
      && /\/network\/networks\/router(?:\?|$)/.test(response.url())),
    addButton.click(),
  ]);
  expect(networksResponse.ok(), `연결 가능 세그먼트 목록 HTTP ${networksResponse.status()}`).toBeTruthy();

  const networkSearch = page.getByPlaceholder('항목 이름 또는 값을 입력해 주세요.').first();
  await networkSearch.fill(networkName);
  await networkSearch.press('Enter');
  const networkRow = page.locator('tbody tr').filter({ hasText: networkName }).first();
  await expect(networkRow).toBeVisible({ timeout: 15_000 });
  await networkRow.locator('.ant-radio-wrapper').click();
  const subnetRow = page.locator('tbody tr').filter({ hasText: subnetName }).first();
  await expect(subnetRow).toBeVisible({ timeout: 15_000 });
  await subnetRow.locator('.ant-radio-wrapper').click();

  const responsePromise = page.waitForResponse(response => response.request().method() === 'PUT'
    && /\/network\/routers\/[^/]+\/add-router-interface(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  await page.getByRole('button', { name: /추가|Add/, exact: true }).last().click();
  const response = await responsePromise;
  await assertContrabassResponse(response, `라우터 ${routerName} 인터페이스 ${subnetName} 연결`);

  await page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/, { timeout: 20_000 });
  const updatedTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await updatedTab.click();
  const updatedPanel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  await expect.poll(async () => (
    await updatedPanel.getByText(networkName, { exact: true }).count()
    + await updatedPanel.getByText(subnetName, { exact: true }).count()
  ), { timeout: 20_000 }).toBeGreaterThan(0);
}

/** api-auto INT-CON-033과 같은 라우터 정적 경로 대상. */
export const ROUTER_STATIC_ROUTE_DESTINATION = '100.100.100.0/24';

const ROUTER_STATIC_ROUTE_TAB = /정적\s*경로|Static Route/;

async function fillRouteField(
  root: Locator,
  label: RegExp,
  placeholder: RegExp,
  value: string,
): Promise<void> {
  const labeled = root.locator('.ant-form-item, .form-item').filter({ hasText: label }).locator('input').first();
  const input = await labeled.isVisible().catch(() => false)
    ? labeled
    : root.getByPlaceholder(placeholder).first();
  await expect(input, `${value} 입력`).toBeVisible({ timeout: 10_000 });
  await input.fill(value);
}

/** 라우터 상세의 정적 경로 탭에 destination CIDR과 Next hop을 등록한다. */
export async function addRouterStaticRoute(
  page: Page,
  routerName: string,
  nexthop: string,
  destination = ROUTER_STATIC_ROUTE_DESTINATION,
): Promise<void> {
  await openRouterDetail(page, routerName);
  const tab = page.getByRole('tab', { name: ROUTER_STATIC_ROUTE_TAB }).first();
  await expect(tab, '정적 경로 탭').toBeVisible({ timeout: 15_000 });
  await tab.click();
  const panel = page.getByRole('tabpanel', { name: ROUTER_STATIC_ROUTE_TAB }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').first());
  const addButton = panel.getByRole('button', { name: /정적 경로 추가|경로 추가|\+\s*생성|생성|추가|Add/ }).first();
  await expect(addButton, '정적 경로 추가').toBeVisible({ timeout: 10_000 });
  await addButton.click();

  const surface = await waitForCreateSurface(page, /정적\s*경로|Static Route/);
  await fillRouteField(surface, /대상|Destination|CIDR/, /CIDR|대상|100\./, destination);
  await fillRouteField(surface, /Next\s*hop|넥스트\s*홉|다음 홉/, /Next|hop|넥스트|다음 홉/, nexthop);

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'PUT'
    && /\/network\/routers\/[^/]+\/add-extraroutes(?:\?|$)/.test(response.url())
  ), { timeout: 30_000 });
  const submit = surface.getByRole('button', { name: /^(추가|저장|생성|확인|Add|Save|Create)$/ }).last();
  await expect(submit).toBeEnabled({ timeout: 10_000 });
  await submit.click();
  await assertContrabassResponse(await responsePromise, `라우터 ${routerName} 정적 경로 ${destination}`);

  await expect(panel.getByText(destination, { exact: true }).first()).toBeVisible({ timeout: 20_000 });
  await expect(panel.getByText(nexthop, { exact: true }).first()).toBeVisible({ timeout: 10_000 });
}

/** 라우터 정적 경로를 제거한다. 경로가 없으면 그대로 반환한다. */
export async function removeRouterStaticRoute(
  page: Page,
  routerName: string,
  destination = ROUTER_STATIC_ROUTE_DESTINATION,
): Promise<void> {
  if (!await openParentDetailTab(
    page,
    CONTRABASS_MENU.router.pathPrefix,
    routerName,
    ROUTER_STATIC_ROUTE_TAB,
  )) {
    return;
  }
  const panel = page.getByRole('tabpanel', { name: ROUTER_STATIC_ROUTE_TAB }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').first());
  const row = panel.locator('tbody tr').filter({ hasText: destination }).first();
  if (!await row.isVisible().catch(() => false)) return;

  await openDeleteModal(page, row, destination);
  const responsePromise = page.waitForResponse(response => {
    const method = response.request().method();
    return (method === 'PUT' || method === 'DELETE')
      && /\/network\/routers\/[^/]+\/(?:remove-extraroutes|extraroutes|routes)(?:\?|$)/.test(response.url());
  }, { timeout: 30_000 });
  const [, modal] = await Promise.all([
    responsePromise.then(response => assertContrabassResponse(response, `[삭제] 정적 경로 ${destination}`)),
    confirmDelete(page, destination, {}),
  ]);
  await expect(modal).toBeHidden({ timeout: 30_000 });
  await expect(row).toBeHidden({ timeout: 20_000 });
}

async function selectRadioByText(root: Page | Locator, text: RegExp): Promise<void> {
  // Ant Design은 label과 input이 둘 다 '자동 할당'으로 잡혀 .or()가 strict mode에 걸린다.
  const radio = root.locator('.ant-radio-wrapper').filter({ hasText: text }).first();
  await expect(radio).toBeVisible({ timeout: 10_000 });
  await radio.click();
}

export async function createNetworkPort(
  page: Page,
  configuration: NetworkPortConfiguration,
): Promise<void> {
  const securityGroupName = configuration.securityGroupName ?? 'default';
  await openNetworkDetail(page, configuration.networkName);

  const portTab = page.getByRole('tab', { name: /포트|Port/ }).first();
  await selectDetailTab(page, portTab, /포트|Port/);
  await clickListCreate(page);

  // CONT-05_01_14: 모달이 아니라 세그먼트 상세에서 이동하는 전체 페이지.
  const surface = await waitForCreateSurface(page, /포트 생성|Create Port/);
  await waitForContrabassReady(page);

  await fillPlaceholder(surface, /이름을 입력해 주세요/, configuration.portName);
  const descriptionInput = surface.getByPlaceholder(/설명을 입력해 주세요/).first();
  if (await descriptionInput.isVisible().catch(() => false)) {
    await descriptionInput.fill(configuration.description);
  }

  await selectRadioByText(surface, /^자동 할당$|^Auto Assign$/);
  await selectRadioByText(surface, /^일반$|^Normal$/);

  if (configuration.fixedIp) {
    // CONT-05_01_14 (26.4.7): 사용자 지정은 서브넷 드롭다운을 숨기고 고정 IP 입력만 연다.
    const ipCustom = surface.locator('.ant-radio-wrapper')
      .filter({ hasText: /^사용자 지정$|^Custom$/ })
      .last();
    await expect(ipCustom).toBeVisible({ timeout: 10_000 });
    await ipCustom.click();
    const fixedIpInput = surface.locator('.ant-form-item, .form-item').filter({ hasText: /^고정 IP/ }).locator('input').first()
      .or(surface.getByPlaceholder(/고정 IP를 입력해 주세요|고정 IP/).first());
    await expect(fixedIpInput).toBeEnabled({ timeout: 10_000 });
    await fixedIpInput.fill(configuration.fixedIp);
  } else {
    await selectRadioByText(surface, /서브넷 선택|Select Subnet/);
    await selectByLabel(surface, /^서브넷$|Subnet/, configuration.subnetName);
  }

  await setToggle(surface, /포트 보안|Port Security/, true);
  await selectByLabel(surface, /보안 그룹|Security Group/, securityGroupName);

  await submitCreateForm(
    page,
    surface,
    (url, method) => method === 'POST' && /\/network\/ports(?:\?|$)/.test(url),
    `포트 ${configuration.portName} 생성`,
  );

  await expect.poll(async () => {
    if (await portTab.isVisible().catch(() => false)
      && await portTab.getAttribute('aria-selected') !== 'true') {
      await portTab.click();
    }
    return page.locator('tbody tr').filter({ hasText: configuration.portName }).count();
  }, { timeout: 30_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}
