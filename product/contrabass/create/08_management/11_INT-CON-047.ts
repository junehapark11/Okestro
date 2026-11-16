import { createInstance, presetInstanceOptions, recordCreatedInstance } from '../../support/instance-create';
import { waitForInstancesMigratedByApi, waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  TEST_ENV,
} from '../../support/env';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassList, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';
import {
  findInstanceRow,
  readInstanceHost,
  readInstanceId,
} from '../../support/nova-instance';

const MIGRATION_INSTANCE_COUNT = 2;
const MIGRATION_TIMEOUT_MS = 15 * 60_000;

/*
 * 이동 대상 호스트. 런처 08_management > 마이그레이션 관련 설정에서 저장한 MIGRATION_TARGET_HOST를 쓰고,
 * 자동을 고르거나 런처 없이 실행하면 비어 있어 CPU·메모리 할당률이 가장 낮은 호스트로 이동한다.
 */
function configuredTargetHost(): string | undefined {
  return process.env.MIGRATION_TARGET_HOST?.trim() || undefined;
}

/*
 * 블록 마이그레이션 사용 여부. 런처 08_management > 마이그레이션 관련 설정에서 저장한 BLOCK_MIGRATION을 쓰고, 없으면 미사용.
 * - 미사용: 공유 스토리지(Ceph, NFS 등) 환경
 * - 사용: 호스트 로컬 디스크 환경
 */
function useBlockMigration(): boolean {
  return process.env.BLOCK_MIGRATION?.trim().toLowerCase() === 'true';
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

async function createMigrationInstance(
  page: Page,
  names: string[],
  index: number,
  hostName?: string,
  availabilityZone?: string,
): Promise<string> {
  const name = generateResourceName(`vm-mig${index}`);
  await createInstance(page, {
    ...presetInstanceOptions(),
    name,
    description: 'BQA Test Multi Migration Instance',
    hostName,
    availabilityZone,
  });
  // 생성 요청이 성공한 이름은 바로 기록해, 다음 생성이 실패해도 삭제 시나리오가 정리할 수 있게 한다.
  names.push(name);
  recordCreatedInstance(IDS_KEYS.MIGRATION_INSTANCE_NAMES, name, names.join(','));
  console.log(` >> 인스턴스 생성 요청 완료 (${index}/${MIGRATION_INSTANCE_COUNT}): ${name}${hostName ? ` → ${hostName}` : ''}`);
  return name;
}

/**
 * 관리 > 호스트 > 컴퓨트 표에서 호스트의 가용성 존을 읽는다.
 * 호스트 지정 생성은 가용성 존을 먼저 골라야 하는데, 환경마다 존 이름이 달라(nova, internal 등) 고정값을 쓰지 않는다.
 */
async function hostAvailabilityZone(page: Page, hostName: string): Promise<string> {
  await openComputeHostList(page);
  const row = await findTableRow(page, hostName);
  const table = page.locator('table').filter({ has: row }).first();
  const headers = (await table.locator('thead th').allInnerTexts()).map(text => text.replace(/\s+/g, ' ').trim());
  const headerIndex = headers.findIndex(header => /^가용성\s*존|^Availability\s*Zone/i.test(header));
  if (headerIndex < 0) {
    throw new Error(` >> 컴퓨트 호스트 표에서 가용성 존 열을 찾지 못했습니다: ${headers.join(' | ')}`);
  }
  const cells = (await row.locator('td').allInnerTexts()).map(text => text.replace(/\s+/g, ' ').trim());
  // 행에 선택 칸 등이 더 있으면 제목과 칸 수가 달라 뒤쪽 기준으로 맞춘다.
  const zone = cells[headerIndex + Math.max(0, cells.length - headers.length)] ?? '';
  if (!zone || zone === '-') {
    throw new Error(` >> 호스트 ${hostName}의 가용성 존을 읽지 못했습니다.`);
  }
  console.log(` >> 출발 호스트 ${hostName} 가용성 존: ${zone}`);
  return zone;
}

async function instanceHost(page: Page, name: string): Promise<string> {
  return readInstanceHost(page, await findInstanceRow(page, name));
}

/**
 * 이동 호스트를 직접 고른 경우, 그 호스트를 제외한 ENABLED·UP 호스트 중
 * CPU·메모리 사용률 합이 가장 낮은 호스트를 출발 호스트로 고른다.
 * (VM1을 자동 배치하면 우연히 이동 호스트에 생성되어 출발=도착이 될 수 있다.)
 */
async function chooseSourceHostExcluding(page: Page, targetHost: string): Promise<string> {
  await openComputeHostList(page);
  // 상태 배지는 CSS로 대문자 표시될 수 있어 대소문자를 구분하지 않는다.
  const rows = page.locator('tbody tr').filter({ hasText: /\benabled\b/i }).filter({ hasText: /\bup\b/i });
  await expect(rows.first()).toBeVisible({ timeout: 20_000 });

  const hosts: { name: string; usage: number }[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    const name = (await row.getByRole('link').first().innerText({ timeout: 5_000 }).catch(async () => (
      (await row.locator('td').allInnerTexts()).map(text => text.trim()).find(Boolean) ?? ''
    ))).trim();
    const percents = [...(await row.innerText()).matchAll(/([\d.]+)\s*%/g)].map(match => Number(match[1]));
    if (!name || name === targetHost) continue;
    hosts.push({ name, usage: percents.slice(0, 2).reduce((sum, value) => sum + value, 0) });
  }
  if (hosts.length === 0) {
    throw new Error(` >> 이동 호스트(${targetHost}) 외에 VM을 만들 ENABLED·UP 호스트가 없습니다.`);
  }

  const source = [...hosts].sort((a, b) => a.usage - b.usage)[0];
  console.log(` >> 출발 호스트 선택: ${source.name} (이동 호스트 ${targetHost} 제외, 후보: ${hosts.map(h => `${h.name} ${h.usage.toFixed(1)}`).join(', ')})`);
  return source.name;
}

/**
 * 다중 마이그레이션은 호스트 단위로 실행하므로 인스턴스 2대를 같은 호스트에 만든다.
 * - 이동 호스트 자동: 1번째는 자동 배치하고, 2번째는 1번째가 뜬 호스트로 지정한다.
 * - 이동 호스트 직접 선택: 이동 호스트가 아닌 출발 호스트를 먼저 정하고 2대 모두 그 호스트로 지정한다.
 */
async function createMigrationInstances(
  page: Page,
  testInfo: TestInfo,
): Promise<{ names: string[]; sourceHost: string }> {
  const names: string[] = [];
  const targetHost = configuredTargetHost();
  const pinnedSource = targetHost ? await chooseSourceHostExcluding(page, targetHost) : undefined;

  const pinnedZone = pinnedSource ? await hostAvailabilityZone(page, pinnedSource) : undefined;
  const first = await createMigrationInstance(page, names, 1, pinnedSource, pinnedZone);
  let sourceHost = pinnedSource;
  if (!sourceHost) {
    await waitForInstancesReadyByApi(page, [first], TEST_ENV.projectName);
    sourceHost = await instanceHost(page, first);
  }
  const sourceZone = pinnedZone ?? await hostAvailabilityZone(page, sourceHost);
  for (let index = 2; index <= MIGRATION_INSTANCE_COUNT; index += 1) {
    await createMigrationInstance(page, names, index, sourceHost, sourceZone);
  }

  await waitForInstancesReadyByApi(page, names, TEST_ENV.projectName);
  for (const name of names) {
    const host = await instanceHost(page, name);
    if (host !== sourceHost) {
      throw new Error(` >> ${name}이(가) 지정한 호스트(${sourceHost})가 아닌 ${host}에 생성되었습니다.`);
    }
    console.log(` >> ${name} ACTIVE / RUNNING 확인, 호스트: ${host}`);
  }

  await captureStep(page, testInfo, 'INT-CON-047-instances');
  return { names, sourceHost };
}

/** 관리 > 호스트 > 컴퓨트 탭으로 이동한다. */
async function openComputeHostList(page: Page): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.host);
  const computeTab = page.getByRole('tab', { name: /^컴퓨트$|^Compute$/ }).first();
  await expect(computeTab).toBeVisible({ timeout: 15_000 });
  await computeTab.click();
  await waitForContrabassListReady(page);
}

type TargetHostCandidate = {
  name: string;
  cpuPercent: number;
  memoryPercent: number;
  row: Locator;
};

/** "이동 호스트" 표의 UP 호스트와 할당률(가상 CPU, 가상 메모리 순)을 읽는다. */
async function readTargetHostCandidates(modal: Locator): Promise<TargetHostCandidate[]> {
  const table = modal.locator('table').filter({ hasText: '가상 CPU 할당률' }).first();
  await expect(table).toBeVisible({ timeout: 20_000 });
  const rows = table.locator('tbody tr').filter({ has: modal.page().locator('input[type="radio"]') });
  await expect(rows.first()).toBeVisible({ timeout: 20_000 });

  const candidates: TargetHostCandidate[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    const cells = (await row.locator('td').allInnerTexts()).map(text => text.replace(/\s+/g, ' ').trim());
    const text = cells.join(' ');
    if (!/\bUP\b/i.test(text)) continue;
    const name = cells.find(cell => cell && !/^(UP|DOWN)$/i.test(cell)) ?? '';
    const percents = [...text.matchAll(/([\d.]+)\s*%/g)].map(match => Number(match[1]));
    if (!name || percents.length < 2) continue;
    candidates.push({ name, cpuPercent: percents[0], memoryPercent: percents[1], row });
  }
  return candidates;
}

/** 지정 호스트가 있으면 그 호스트, 없으면 CPU·메모리 할당률 평균이 가장 낮은 호스트를 고른다. */
function chooseTargetHost(candidates: TargetHostCandidate[], sourceHost: string): TargetHostCandidate {
  const available = candidates.filter(candidate => candidate.name !== sourceHost);
  const summary = available.map(c => `${c.name}(CPU ${c.cpuPercent}%, MEM ${c.memoryPercent}%)`).join(', ');
  if (available.length === 0) {
    throw new Error(` >> ${sourceHost}에서 이동할 수 있는 UP 호스트가 없습니다.`);
  }

  const configured = configuredTargetHost();
  if (configured) {
    const target = available.find(candidate => candidate.name === configured);
    if (!target) {
      throw new Error(` >> 선택한 이동 호스트(${configured})를 이동 호스트 목록에서 찾지 못했습니다. 선택 가능: ${summary}`);
    }
    console.log(` >> 지정한 이동 호스트 사용: ${configured} / 후보: ${summary}`);
    return target;
  }

  const target = [...available].sort((a, b) => (
    (a.cpuPercent + a.memoryPercent) - (b.cpuPercent + b.memoryPercent)
  ))[0];
  console.log(` >> 할당률이 가장 낮은 이동 호스트 자동 선택: ${target.name} / 후보: ${summary}`);
  return target;
}

function commonPrefix(values: readonly string[]): string {
  return values.reduce((prefix, value) => {
    let index = 0;
    while (index < prefix.length && prefix[index] === value[index]) index += 1;
    return prefix.slice(0, index);
  });
}

/*
 * 왼쪽 "전체 인스턴스"에서 대상 인스턴스를 체크한다. 체크하면 오른쪽 "선택 인스턴스"로 들어간다.
 * - 검색어는 태그로 쌓이고 모두 만족(AND)하는 항목만 보인다.
 * - 검색 조건이 바뀌면 앞서 체크한 선택이 풀린다.
 * 그래서 대상 이름의 공통 앞부분으로 한 번만 검색하고, 이름이 정확히 같은 항목만 체크한다("전체 선택" 미사용).
 */
async function selectInstances(modal: Locator, instanceNames: readonly string[]): Promise<void> {
  const allPanel = modal.locator('div')
    .filter({ hasText: '전체 선택' })
    .filter({ has: modal.page().getByPlaceholder(/항목 이름 또는 값을 입력해 주세요/) })
    .last();
  const search = allPanel.getByPlaceholder(/항목 이름 또는 값을 입력해 주세요/).first();
  await expect(search).toBeVisible({ timeout: 15_000 });

  const keyword = commonPrefix(instanceNames).replace(/[-\d]+$/, '');
  if (keyword) {
    await search.fill(keyword);
    await search.press('Enter');
    console.log(` >> 전체 인스턴스 검색: ${keyword}`);
  }

  for (const name of instanceNames) {
    // 항목 글자는 "이름ACTIVE"처럼 상태 배지와 붙어 읽히므로, 이름 칸(.label)이 정확히 같은 항목을 고른다.
    const item = allPanel.locator('.ant-checkbox-wrapper').filter({
      has: modal.page().locator('.label').getByText(name, { exact: true }),
    }).first();
    await expect(item, `${name} 인스턴스 체크박스`).toBeVisible({ timeout: 15_000 });
    const checkbox = item.locator('input[type="checkbox"]').first();
    if (!await checkbox.isChecked()) await item.click();
    await expect(checkbox).toBeChecked();
  }
}

/**
 * "선택 인스턴스" 표에 대상만 있는지 확인하고, 블록 마이그레이션 헤더 체크박스로 일괄 켜거나 끈다.
 * 행마다 첫 번째 "적용" 체크박스가 블록 마이그레이션 열이다.
 */
async function setBlockMigrationForSelection(
  modal: Locator,
  instanceNames: readonly string[],
  enabled: boolean,
): Promise<void> {
  const table = modal.locator('table').filter({ hasText: '블록 마이그레이션' }).last();
  await expect(table).toBeVisible({ timeout: 15_000 });
  const rows = table.locator('tbody tr').filter({ hasText: /\S/ }).filter({ hasNotText: '선택된 인스턴스가 없습니다' });
  await expect(rows).toHaveCount(instanceNames.length, { timeout: 15_000 });
  for (const name of instanceNames) {
    await expect(rows.filter({ hasText: name })).toHaveCount(1);
  }

  const header = table.locator('thead th').filter({ hasText: '블록 마이그레이션' });
  const headerCheckbox = header.locator('input[type="checkbox"]').first();
  if (await headerCheckbox.isChecked() !== enabled) {
    await header.locator('.ant-checkbox-wrapper, .ant-checkbox').first().click();
  }

  for (let index = 0; index < instanceNames.length; index += 1) {
    const rowCheckbox = rows.nth(index).locator('input[type="checkbox"]').first();
    if (enabled) await expect(rowCheckbox).toBeChecked();
    else await expect(rowCheckbox).not.toBeChecked();
  }
  console.log(` >> 블록 마이그레이션: ${enabled ? '사용' : '사용 안 함'}`);
}

/**
 * 확인 클릭 후 추가 확인 팝업이 뜨면 확인하고, 마이그레이션 요청 응답을 검증한다.
 * 요청: POST /compute/servers/maintenance-execution { sourceNode, targetNode, vmList[] }
 * 응답 data: { totalCount, successCount, failedCount, migrationFailVmList[] }
 */
async function dismissMultiMigrationAlerts(modal: Locator): Promise<void> {
  for (const closeButton of await modal.locator('.ant-alert .ant-alert-close-icon, button[aria-label="close"]').all()) {
    if (await closeButton.isVisible().catch(() => false)) {
      await closeButton.click().catch(() => undefined);
    }
  }
}

async function submitMultiMigration(
  page: Page,
  modal: Locator,
  instanceCount: number,
  blockMigration: boolean,
): Promise<void> {
  await dismissMultiMigrationAlerts(modal);
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/servers\/maintenance-execution/.test(response.url())
  ), { timeout: 180_000 });

  const confirm = modal.getByRole('button', { name: '확인', exact: true }).last();
  await expect(confirm).toBeVisible({ timeout: 15_000 });
  await expect(confirm).toBeEnabled({ timeout: 30_000 });
  await confirm.click();

  const confirmDialog = page.locator('.ant-modal-confirm:visible, .ant-popconfirm:visible').last();
  if (await confirmDialog.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true).catch(() => false)) {
    await confirmDialog.getByRole('button', { name: /^(확인|예|OK)$/ }).last().click();
  }

  const response = await responsePromise;
  // 화면 체크 상태가 요청에도 그대로 실렸는지 확인한다.
  const vmList = (response.request().postDataJSON() as { vmList?: { vmName?: string; isBlockMigration?: boolean }[] } | null)?.vmList ?? [];
  const mismatched = vmList.filter(vm => vm.isBlockMigration !== blockMigration);
  if (vmList.length !== instanceCount || mismatched.length > 0) {
    throw new Error(` >> 다중 마이그레이션 요청의 블록 마이그레이션 값이 선택(${blockMigration})과 다릅니다: ${JSON.stringify(vmList)}`);
  }
  await assertContrabassResponse(response, '다중 마이그레이션');
  const result = ((await response.json().catch(() => ({}))) as { data?: Record<string, unknown> }).data ?? {};
  if (Number(result.successCount) !== instanceCount || Number(result.failedCount ?? 0) !== 0) {
    throw new Error(` >> 다중 마이그레이션 요청 결과가 성공이 아닙니다: ${JSON.stringify(result)}`);
  }
}

/**
 * 관리 > 호스트 > 컴퓨트 → 출발 호스트 행 작업 > 다중 마이그레이션.
 * 이동 호스트를 고르고 047 인스턴스만 선택해, 선택한 블록 마이그레이션 설정으로 이동한다.
 */
async function migrateInstances(
  page: Page,
  testInfo: TestInfo,
  instanceNames: readonly string[],
  sourceHost: string,
): Promise<string> {
  await openComputeHostList(page);
  const sourceRow = await findTableRow(page, sourceHost);
  await openRowAction(page, sourceRow, /^다중 마이그레이션$/);
  const modal = await waitForCreateSurface(page, '다중 마이그레이션');

  const target = chooseTargetHost(await readTargetHostCandidates(modal), sourceHost);
  const radio = target.row.locator('input[type="radio"]').first();
  await target.row.locator('.ant-radio-wrapper, .ant-radio').first().click();
  await expect(radio).toBeChecked();

  const blockMigration = useBlockMigration();
  await selectInstances(modal, instanceNames);
  await setBlockMigrationForSelection(modal, instanceNames, blockMigration);
  await captureStep(page, testInfo, 'INT-CON-047-multi-migration');

  await submitMultiMigration(page, modal, instanceNames.length, blockMigration);
  console.log(` >> 다중 마이그레이션 요청 완료: ${sourceHost} → ${target.name} (${instanceNames.join(', ')})`);
  return target.name;
}

async function waitForInstancesOnHost(
  page: Page,
  testInfo: TestInfo,
  instances: readonly { id: string; name: string }[],
  sourceHost: string,
  targetHost: string,
): Promise<void> {
  await waitForInstancesMigratedByApi(page, instances, TEST_ENV.projectName, {
    sourceHost,
    targetHost,
    timeout: MIGRATION_TIMEOUT_MS,
  });
  await openContrabassList(page, CONTRABASS_MENU.instance.pathPrefix, TEST_ENV.projectName);
  for (const { name } of instances) {
    const row = await findTableRow(page, name);
    const host = await readInstanceHost(page, row);
    expect(host, `${name}의 화면 호스트가 목적지와 일치해야 합니다.`).toBe(targetHost);
  }
  await captureStep(page, testInfo, 'INT-CON-047-instances-migrated');
}

/** 관리 > 호스트에서 이동 호스트 상세 → 마이그레이션 이력 탭에 완료 이력이 있는지 확인한다. */
async function verifyMigrationHistory(
  page: Page,
  testInfo: TestInfo,
  instanceNames: readonly string[],
  sourceHost: string,
  targetHost: string,
): Promise<void> {
  const historyTab = page.getByRole('tab', { name: '마이그레이션 이력', exact: true }).first();
  const instanceTab = page.getByRole('tab', { name: '인스턴스', exact: true }).first();
  /** 호스트 목록 → 이동 호스트 이름 클릭 → "마이그레이션 이력" 탭. */
  const openHistory = async () => {
    await openComputeHostList(page);
    const hostRow = await findTableRow(page, targetHost);
    await hostRow.getByText(targetHost, { exact: true }).first().click();
    await expect(historyTab).toBeVisible({ timeout: 20_000 });
    await historyTab.click();
    await waitForContrabassListReady(page).catch(() => undefined);
  };
  await openHistory();

  // 이미 선택된 "마이그레이션 이력" 탭을 다시 눌러도 목록을 새로 불러오지 않아서 "인스턴스" 탭에 갔다가 돌아온다.
  // 상세 화면의 새로고침 버튼(clickListRefresh)은 호스트 목록으로 돌아가 버려서 쓰지 않는다(2026-11-16 실패 원인).
  // 그래도 상세 화면을 벗어났으면 이력 화면을 처음부터 다시 연다.
  const reloadHistory = async () => {
    if (await instanceTab.isVisible().catch(() => false) && await historyTab.isVisible().catch(() => false)) {
      await instanceTab.click();
      await waitForContrabassListReady(page).catch(() => undefined);
      await historyTab.click();
      await waitForContrabassListReady(page).catch(() => undefined);
      return;
    }
    console.log(` >> ${targetHost} 상세 화면을 벗어나 마이그레이션 이력을 다시 엽니다.`);
    await openHistory();
  };

  const route = new RegExp(`${escapeRegExp(sourceHost)}\\s*>\\s*${escapeRegExp(targetHost)}`);
  let lastStatus = '';
  await expect.poll(async () => {
    const pending: string[] = [];
    for (const name of instanceNames) {
      const row = page.locator('tbody tr').filter({ hasText: name }).filter({ hasText: route }).first();
      const text = (await row.innerText({ timeout: 2_000 }).catch(() => '')).replace(/\s+/g, ' ');
      if (!/마이그레이션 완료/.test(text)) pending.push(`${name}: ${text || '이력 없음'}`);
    }
    lastStatus = pending.join(' | ');
    if (pending.length === 0) return 'OK';
    // 다시 불러오기 중 오류(클릭 시간 초과 등)가 나도 대기를 끝내지 않고 다음 확인에서 다시 연다.
    await reloadHistory().catch(error => {
      console.log(` >> 이력 다시 불러오기 실패(다음 확인에서 재시도): ${error instanceof Error ? error.message.split('\n')[0] : error}`);
    });
    return lastStatus;
  }, {
    timeout: 5 * 60_000,
    intervals: [5_000, 10_000],
    message: `${targetHost} 마이그레이션 이력에서 ${sourceHost} > ${targetHost} 완료 이력을 찾지 못했습니다.`,
  }).toBe('OK').catch(error => {
    throw new Error(
      `${targetHost} 마이그레이션 이력에서 ${sourceHost} > ${targetHost} 완료 이력을 찾지 못했습니다. 마지막 상태: ${lastStatus}`,
      { cause: error },
    );
  });
  console.log(` >> ${targetHost} 마이그레이션 이력 확인 완료`);
  await captureStep(page, testInfo, 'INT-CON-047-migration-history');
}

/**
 * INT-CON-047 호스트 간 다중 인스턴스 마이그레이션 및 이력 확인.
 * 같은 호스트에 인스턴스 2대 생성 → 다중 마이그레이션(블록) → 호스트 변경 확인 → 이동 호스트 이력 확인.
 */
export async function verifyMultiInstanceMigration(page: Page, testInfo: TestInfo): Promise<void> {
  const { names, sourceHost } = await step(1, 4, '마이그레이션 인스턴스 생성', async () => {
    const created = await createMigrationInstances(page, testInfo);
    detail({ instances: created.names.join(', '), project: TEST_ENV.projectName, host: created.sourceHost });
    return created;
  });
  const { targetHost, instances } = await step(2, 4, '다중 마이그레이션 폼 입력', async () => {
    const instances: { id: string; name: string }[] = [];
    for (const name of names) {
      const row = await findInstanceRow(page, name);
      instances.push({ id: await readInstanceId(row, name), name });
    }
    const target = await migrateInstances(page, testInfo, names, sourceHost);
    detail({ route: `${sourceHost} > ${target}`, block: useBlockMigration() ? '사용' : '사용 안 함' });
    return { targetHost: target, instances };
  });
  await step(3, 4, '인스턴스 호스트 변경 확인', async () => {
    detail({
      instances: names.join(', '),
      route: `${sourceHost} → ${targetHost}`,
      path: CONTRABASS_MENU.instance.pathPrefix,
    });
    await waitForInstancesOnHost(page, testInfo, instances, sourceHost, targetHost);
  });
  await step(4, 4, '마이그레이션 이력 확인', () => (
    verifyMigrationHistory(page, testInfo, names, sourceHost, targetHost)
  ));
}
