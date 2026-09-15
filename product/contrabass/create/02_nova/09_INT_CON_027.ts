import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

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
  clickListRefresh,
  createNovaInstance,
  fillPlaceholder,
  findTableRow,
  openContrabassMenuList,
  openInstanceListByMenu,
  pageCreateSurface,
  selectByLabel,
  submitCreateForm,
  waitForContrabassListReady,
  waitForCreateSurface,
} from '../../utils';

const POLICY = /Anti-?A[f]*inity|안티[\s-]*어피니티/i;

async function selectPlacementPolicy(root: Page | Locator): Promise<void> {
  const page = 'goto' in root ? root : root.page();
  const radio = root.getByRole('radio', { name: POLICY }).first();
  if (await radio.isVisible().catch(() => false)) {
    await radio.check();
    await expect(radio).toBeChecked();
    return;
  }

  const radioWrapper = root.locator('.ant-radio-wrapper').filter({ hasText: POLICY }).first();
  if (await radioWrapper.isVisible().catch(() => false)) {
    await radioWrapper.click();
    const input = radioWrapper.locator('input[type="radio"]').first();
    await expect(input).toBeChecked();
    return;
  }

  await selectByLabel(root, /배치 방식|배치 정책|정책/, POLICY);
  const selected = page.locator('.ant-select-selection-item').filter({ hasText: POLICY }).first();
  await expect(selected).toBeVisible({ timeout: 10_000 });
}

function isEnabledUpHost(rowText: string): boolean {
  const text = rowText.replace(/\s+/g, ' ');
  if (/disabled/i.test(text) || /\bdown\b/i.test(text)) return false;
  return /\benabled\b/i.test(text) && /\bup\b/i.test(text);
}

async function countEnabledUpComputeHosts(page: Page, testInfo: TestInfo): Promise<number> {
  await openContrabassMenuList(page, CONTRABASS_MENU.host);
  const computeTab = page.getByRole('tab', { name: /^컴퓨트$|^Compute$/ }).first();
  await expect(computeTab).toBeVisible({ timeout: 15_000 });
  await computeTab.click();
  await waitForContrabassListReady(page);

  let total = 0;
  for (let pageIndex = 0; pageIndex < 20; pageIndex += 1) {
    const rows = page.locator('tbody tr');
    const count = await rows.count();
    for (let index = 0; index < count; index += 1) {
      const text = (await rows.nth(index).innerText()).trim();
      if (!text || /데이터 없음|no data/i.test(text)) continue;
      if (isEnabledUpHost(text)) total += 1;
    }
    const next = page.locator('.ant-pagination-next:not(.ant-pagination-disabled)').first();
    if (!(await next.isVisible().catch(() => false))) break;
    await next.click();
    await waitForContrabassListReady(page);
  }
  if (total < 1) {
    throw new Error('[관리 > 호스트 > 컴퓨트]에서 Enabled 이면서 Up인 호스트가 없습니다.');
  }
  await captureStep(page, testInfo, 'INT_CON_027-available-hosts');
  return total;
}

async function createPlacementGroupInstance(
  page: Page,
  name: string,
  groupName: string,
): Promise<Locator> {
  return createNovaInstance(page, {
    role: 'DHCP',
    name,
    description: 'BQA Test Anti-Affinity Instance',
    idsKey: IDS_KEYS.BATCH_INSTANCE_NAMES,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    placementGroupName: groupName,
    skipIdsSave: true,
    skipStatusWait: true,
  });
}

async function readBatchListRows(page: Page, groupName: string): Promise<string[]> {
  const rows = page.locator('tbody tr').filter({ hasText: groupName });
  const count = await rows.count();
  const texts: string[] = [];
  for (let index = 0; index < count; index += 1) {
    const text = (await rows.nth(index).innerText()).replace(/\s+/g, ' ').trim();
    if (text && !/데이터 없음|no data/i.test(text)) texts.push(text);
  }
  return texts;
}

async function waitForBatchInstanceList(
  page: Page,
  groupName: string,
  activeNames: readonly string[],
  overflowName: string,
): Promise<string[]> {
  await openInstanceListByMenu(page);
  await findTableRow(page, groupName);
  let rows: string[] = [];
  await expect.poll(async () => {
    await clickListRefresh(page);
    await findTableRow(page, groupName);
    rows = await readBatchListRows(page, groupName);
    const activeOk = activeNames.every(name => (
      rows.some(text => text.includes(name) && /ACTIVE|활성/i.test(text))
    ));
    if (!activeOk) return false;
    return rows.some(text => text.includes(overflowName) && /ERROR|FAILED|오류|실패/i.test(text));
  }, {
    timeout: 10 * 60_000,
    intervals: [10_000, 15_000, 20_000],
    message: `배치 그룹 ${groupName} 검색 목록에서 인스턴스 상태가 확인되지 않았습니다.`,
  }).toBe(true);
  return rows;
}

async function verifyBatchMemberHosts(
  page: Page,
  activeNames: readonly string[],
  overflowName: string,
): Promise<void> {
  const firstMember = page.getByText(activeNames[0], { exact: true }).first();
  await expect(firstMember).toBeVisible({ timeout: 20_000 });
  const table = page.locator('table').filter({ has: firstMember }).first();
  await expect(table).toBeVisible({ timeout: 20_000 });

  const headers = (await table.locator('thead th').allInnerTexts())
    .map(header => header.replace(/\s+/g, ' ').trim());
  const hostColumnIndex = headers.findIndex(header => /^호스트$|^Host$/i.test(header));
  if (hostColumnIndex < 0) {
    throw new Error(`배치 그룹 상세에서 호스트 열을 찾지 못했습니다: ${headers.join(' | ')}`);
  }

  const hosts: string[] = [];
  for (const name of activeNames) {
    const row = table.locator('tbody tr').filter({ hasText: name }).first();
    await expect(row).toBeVisible({ timeout: 20_000 });
    const host = (await row.locator('td').nth(hostColumnIndex).innerText()).trim();
    expect(host, `${name}의 호스트 정보가 비어 있습니다.`).not.toBe('');
    hosts.push(host);
  }
  expect(
    new Set(hosts).size,
    `Anti-Affinity 호스트 배치 결과: ${hosts.join(', ')}`,
  ).toBe(activeNames.length);

  await expect(page.getByText(overflowName, { exact: true }).first())
    .toBeVisible({ timeout: 20_000 });
}

export async function createAntiAffinityServerGroup(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  await openContrabassMenuList(page, CONTRABASS_MENU.serverGroup);
  await clickListCreate(page);
  const form = await waitForCreateSurface(page, /배치 그룹 생성|서버 그룹 생성/);
  const groupName = generateResourceName('batch');
  const input = form.getByLabel(/이름/).first()
    .or(form.getByPlaceholder(/이름/).first());
  await expect(input).toBeVisible({ timeout: 10_000 });
  await input.fill(groupName);
  const description = form.getByPlaceholder(/설명/).first();
  if (await description.isVisible().catch(() => false)) {
    await fillPlaceholder(form, /설명/, 'BQA Test Anti-Affinity Batch Group');
  }

  await selectPlacementPolicy(form);
  const projectRow = form.locator('tbody tr').filter({ hasText: projectName }).first();
  if (await projectRow.isVisible().catch(() => false)) {
    const projectRadio = projectRow.getByRole('radio').first();
    await projectRadio.check();
    await expect(projectRadio).toBeChecked();
  }

  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/compute\/server-groups(?:\?|$)/.test(url),
    'Anti-Affinity 배치 그룹 생성',
  );
  saveIdsEnv(IDS_KEYS.SERVER_GROUP_NAME, groupName);
  const groupRow = await findTableRow(page, groupName);
  await expect(groupRow).toContainText(POLICY);
  await captureStep(page, testInfo, 'INT_CON_027-group');

  const hostCount = await countEnabledUpComputeHosts(page, testInfo);
  const stamp = generateResourceName('batch');
  const names = Array.from({ length: hostCount }, (_, index) => `${stamp}-${index + 1}`);
  const overflowName = `${stamp}-${hostCount + 1}`;
  const createdNames: string[] = [];
  for (const name of names) {
    await createPlacementGroupInstance(page, name, groupName);
    createdNames.push(name);
    saveIdsEnv(IDS_KEYS.BATCH_INSTANCE_NAMES, createdNames.join(','));
  }
  await createPlacementGroupInstance(page, overflowName, groupName);
  createdNames.push(overflowName);
  saveIdsEnv(IDS_KEYS.BATCH_INSTANCE_NAMES, createdNames.join(','));

  const batchRows = await waitForBatchInstanceList(
    page,
    groupName,
    names,
    overflowName,
  );
  expect(batchRows.length, `배치 검색 결과: ${batchRows.join(' | ')}`)
    .toBeGreaterThanOrEqual(names.length + 1);
  await captureStep(page, testInfo, 'INT_CON_027-instances');

  await openContrabassMenuList(page, CONTRABASS_MENU.serverGroup);
  const detailRow = await findTableRow(page, groupName);
  await detailRow.getByRole('link', { name: groupName, exact: true }).click();
  await verifyBatchMemberHosts(page, names, overflowName);
  await captureStep(page, testInfo, 'INT_CON_027-success');
}
