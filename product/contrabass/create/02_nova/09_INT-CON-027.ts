import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, resource, step } from '../../../../common/log/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, clickListRefresh, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';
import {
  clickListCreate,
  fillPlaceholder,
  pageCreateSurface,
  selectByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';
import { createNovaInstance, openInstanceListByMenu } from '../../support/nova-instance';
import { countEnabledUpComputeHosts } from './nova-ui';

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
  const projectName = TEST_ENV.projectName;
  const groupName = generateResourceName('batch');
  await step(1, 6, '배치 그룹 메뉴 진입', () => (
    openContrabassMenuList(page, CONTRABASS_MENU.serverGroup)
  ));
  await step(2, 6, '배치 그룹 생성 폼 입력', async () => {
    await clickListCreate(page);
    const form = await waitForCreateSurface(page, /배치 그룹 생성|서버 그룹 생성/);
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
    resource('CREATED', 'server_group', groupName);
    detail({ name: groupName, project: projectName, policy: 'Anti-Affinity' });
  });
  await step(3, 6, '배치 그룹 생성 확인', async () => {
    const groupRow = await findTableRow(page, groupName);
    await expect(groupRow).toContainText(POLICY);
    await captureStep(page, testInfo, 'INT-CON-027-group');
  });

  const hostCount = await step(4, 6, '사용 가능 호스트 확인', async () => {
    const count = await countEnabledUpComputeHosts(page);
    if (count < 1) {
      throw new Error('[관리 > 호스트 > 컴퓨트]에서 Enabled 이면서 Up인 호스트가 없습니다.');
    }
    detail({ hosts: count });
    await captureStep(page, testInfo, 'INT-CON-027-available-hosts');
    return count;
  });
  const stamp = generateResourceName('batch');
  const names = Array.from({ length: hostCount }, (_, index) => `${stamp}-${index + 1}`);
  const overflowName = `${stamp}-${hostCount + 1}`;
  await step(5, 6, '배치 그룹 인스턴스 생성', async () => {
    const createdNames: string[] = [];
    for (const name of names) {
      await createPlacementGroupInstance(page, name, groupName);
      createdNames.push(name);
      saveIdsEnv(IDS_KEYS.BATCH_INSTANCE_NAMES, createdNames.join(','));
      resource('CREATED', 'instance', name);
    }
    await createPlacementGroupInstance(page, overflowName, groupName);
    createdNames.push(overflowName);
    saveIdsEnv(IDS_KEYS.BATCH_INSTANCE_NAMES, createdNames.join(','));
    resource('CREATED', 'instance', overflowName);

    const batchRows = await waitForBatchInstanceList(
      page,
      groupName,
      names,
      overflowName,
    );
    expect(batchRows.length, `배치 검색 결과: ${batchRows.join(' | ')}`)
      .toBeGreaterThanOrEqual(names.length + 1);
    await captureStep(page, testInfo, 'INT-CON-027-instances');
  });

  await step(6, 6, '배치 그룹 멤버 호스트 확인', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.serverGroup);
    const detailRow = await findTableRow(page, groupName);
    await detailRow.getByRole('link', { name: groupName, exact: true }).click();
    await verifyBatchMemberHosts(page, names, overflowName);
    await captureStep(page, testInfo, 'INT-CON-027-success');
  });
}
