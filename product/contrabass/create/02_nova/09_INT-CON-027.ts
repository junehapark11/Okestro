import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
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
  selectByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';
import { createInstance, presetInstanceOptions, recordCreatedInstance } from '../../support/instance-create';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { countEnabledUpComputeHosts } from './nova-ui';
import { isContrabassAuthError } from '../../support/session-retry';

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
): Promise<void> {
  return createInstance(page, {
    ...presetInstanceOptions(),
    name,
    description: 'BQA Test Anti-Affinity Instance',
    placementGroupName: groupName,
  });
}

/** 세션 만료로 다시 로그인되면서 생성 화면이 사라진 경우인지 본다(023과 같은 기준). */
function isSessionInterruption(error: unknown): boolean {
  if (isContrabassAuthError(error)) return true;
  const message = error instanceof Error ? error.message : String(error);
  return /확인 버튼|생성 버튼|name: '확인'|name: '생성'|화면에 없습니다|TOKEN_EXPIRED|토큰이 만료/.test(message);
}

/**
 * 배치 그룹 인스턴스를 만든다. 실행 20분 이후 생성 요청 중 세션이 만료되면 공용 재시도가 다시 로그인한 뒤
 * 사라진 생성 화면에서 버튼을 찾다 실패하는데(2026-11-10), 그때 인스턴스가 이미 목록에 있으면 생성된 것으로 보고 계속한다.
 */
async function createPlacementGroupInstanceSafely(page: Page, name: string, groupName: string): Promise<void> {
  try {
    await createPlacementGroupInstance(page, name, groupName);
  } catch (error) {
    if (!isSessionInterruption(error)) throw error;
    await openContrabassMenuList(page, CONTRABASS_MENU.instance);
    const row = await findTableRow(page, name).catch(() => undefined);
    if (!row) throw error;
    console.log(` >> ${name} 생성 중 세션이 끊겼지만 인스턴스가 이미 생성돼 있어 계속 진행합니다.`);
  }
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
    // 프로젝트 표는 늦게 채워진다. 선택하지 않고 생성하면 project 없는 요청이 나가 HTTP 500이 난다.
    // BQA-DEV 같은 이름이나 설명 열의 같은 글자에 걸리지 않도록 「프로젝트」 열 셀이 정확히 같은 행만 고른다.
    const projectTable = form
      .locator('table')
      .filter({ has: page.locator('thead th').filter({ hasText: /^\s*프로젝트\s*$/ }) })
      .first();
    await expect(projectTable, '배치 그룹 생성 화면에 프로젝트 표가 나타나지 않았습니다.')
      .toBeVisible({ timeout: 30_000 });
    const headers = await projectTable.locator('thead th').allInnerTexts();
    const projectColumn = headers.findIndex(header => header.trim() === '프로젝트') + 1;
    const exactName = new RegExp(`^\\s*${projectName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`);
    const projectRow = projectTable
      .locator('tbody tr')
      .filter({ has: page.locator(`td:nth-child(${projectColumn})`).filter({ hasText: exactName }) })
      .first();
    await expect(projectRow, `프로젝트 목록에 ${projectName}이 30초 안에 나타나지 않았습니다.`)
      .toBeVisible({ timeout: 30_000 });
    const projectRadio = projectRow.getByRole('radio').first();
    await projectRadio.check();
    await expect(projectRadio).toBeChecked();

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
  const activeNames = await step(5, 6, '배치 그룹 인스턴스 생성', async () => {
    const createdNames: string[] = [];
    for (const name of names) {
      await createPlacementGroupInstanceSafely(page, name, groupName);
      createdNames.push(name);
      recordCreatedInstance(IDS_KEYS.BATCH_INSTANCE_NAMES, name, createdNames.join(','));
    }
    await createPlacementGroupInstanceSafely(page, overflowName, groupName);
    createdNames.push(overflowName);
    recordCreatedInstance(IDS_KEYS.BATCH_INSTANCE_NAMES, overflowName, createdNames.join(','));

    const readyNames = await waitForInstancesReadyByApi(page, createdNames, TEST_ENV.projectName, {
      allowFailedInstances: true,
    });
    if (readyNames.length === 0) {
      throw new Error(`배치 그룹 ${groupName}에서 ACTIVE / RUNNING 상태인 인스턴스가 없습니다.`);
    }
    await findTableRow(page, groupName);
    detail({ active: readyNames.length, total: createdNames.length });
    await captureStep(page, testInfo, 'INT-CON-027-instances');
    return readyNames;
  });

  await step(6, 6, '배치 그룹 멤버 호스트 확인', async () => {
    await openContrabassMenuList(page, CONTRABASS_MENU.serverGroup);
    const detailRow = await findTableRow(page, groupName);
    await detailRow.getByRole('link', { name: groupName, exact: true }).click();
    // ACTIVE가 된 VM들이 서로 다른 호스트에 배치됐는지(Anti-Affinity)만 확인한다.
    await verifyBatchMemberHosts(page, activeNames, overflowName);
    await captureStep(page, testInfo, 'INT-CON-027-success');
  });
}
