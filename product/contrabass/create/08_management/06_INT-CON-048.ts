import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { clickListRefresh, CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';

type MaintenanceBlockMode = 'all' | 'none' | 'each';

/*
 * 런처(npm test)에서 고른 값.
 * - PW_MAINT_SOURCE_HOST: 유지보수 모드로 전환할 호스트
 * - PW_MAINT_TARGET_HOST: VM을 옮길 이동 호스트
 * - PW_MAINT_BLOCK: "마이그레이션 가능" VM의 블록 마이그레이션 설정(all | none | each)
 * - PW_MAINT_BLOCK_VMS: each일 때 런처에서 미리 정한 { VM 이름: true/false }
 */
function maintenanceOptions(): {
  sourceHost: string;
  targetHost: string;
  blockMode: MaintenanceBlockMode;
  perVm: Record<string, boolean>;
} {
  const sourceHost = process.env.PW_MAINT_SOURCE_HOST?.trim();
  const targetHost = process.env.PW_MAINT_TARGET_HOST?.trim();
  const blockMode = process.env.PW_MAINT_BLOCK?.trim() as MaintenanceBlockMode | undefined;
  if (!sourceHost || !targetHost || !blockMode) {
    throw new Error('[INT-CON-048] 유지보수 호스트·이동 호스트·블록 마이그레이션 설정이 없습니다. npm test 런처에서 실행하세요.');
  }
  if (sourceHost === targetHost) {
    throw new Error(`[INT-CON-048] 유지보수 호스트와 이동 호스트가 같습니다: ${sourceHost}`);
  }
  let perVm: Record<string, boolean> = {};
  if (blockMode === 'each') {
    try {
      perVm = JSON.parse(process.env.PW_MAINT_BLOCK_VMS || '{}') as Record<string, boolean>;
    } catch {
      throw new Error('[INT-CON-048] VM별 블록 마이그레이션 설정(PW_MAINT_BLOCK_VMS)을 읽지 못했습니다.');
    }
  }
  return { sourceHost, targetHost, blockMode, perVm };
}

/**
 * 사전 점검 결과의 VM에 적용할 블록 마이그레이션 값을 정한다.
 * each 모드에서 런처에서 정하지 않은 VM(실행 시점에 새로 생긴 VM)은 체크 안 함으로 처리한다.
 */
function blockMigrationFor(
  options: ReturnType<typeof maintenanceOptions>,
  vmName: string,
): boolean {
  if (options.blockMode === 'all') return true;
  if (options.blockMode === 'none') return false;
  if (vmName in options.perVm) return options.perVm[vmName];
  console.log(`[INT-CON-048] ${vmName}: 런처에서 정하지 않은 VM이라 블록 마이그레이션 체크 안 함으로 처리합니다.`);
  return false;
}

/** each 모드에서 미리 정했지만 사전 점검 결과에 없는 VM을 알려준다. */
function warnMissingVms(options: ReturnType<typeof maintenanceOptions>, precheckVmNames: readonly string[]): void {
  for (const name of Object.keys(options.perVm)) {
    if (!precheckVmNames.includes(name)) {
      console.warn(`[INT-CON-048] ${name}: 런처에서 정했지만 사전 점검 결과에 없습니다.`);
    }
  }
}

/** 관리 > 호스트 > 컴퓨트 탭으로 이동한다. */
export async function openComputeHostList(page: Page): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.host);
  const computeTab = page.getByRole('tab', { name: /^컴퓨트$|^Compute$/ }).first();
  await expect(computeTab).toBeVisible({ timeout: 15_000 });
  await computeTab.click();
  await waitForContrabassListReady(page);
}

/** 유지보수 모드 화면의 "이동 호스트" 표에서 이동 호스트 라디오를 선택한다. */
async function selectTargetHost(modal: Locator, targetHost: string): Promise<void> {
  const row = modal.locator('tbody tr')
    .filter({ has: modal.page().locator('input[type="radio"]') })
    .filter({ has: modal.page().getByText(targetHost, { exact: true }) })
    .first();
  await expect(row, `이동 호스트 ${targetHost}`).toBeVisible({ timeout: 20_000 });
  await row.locator('.ant-radio-wrapper, .ant-radio').first().click();
  await expect(row.locator('input[type="radio"]').first()).toBeChecked();
}

/** 컴퓨트 호스트 표에서 호스트 행의 이용 상태 글자(ENABLED/DISABLED)를 읽는다. 배지 글자는 소문자일 수 있다. */
export async function hostUsageState(page: Page, hostName: string): Promise<'enabled' | 'disabled' | 'unknown'> {
  const text = (await (await findTableRow(page, hostName)).innerText({ timeout: 10_000 })).toLowerCase();
  if (/\bdisabled\b/.test(text)) return 'disabled';
  if (/\benabled\b/.test(text)) return 'enabled';
  return 'unknown';
}

/**
 * 유지보수 모드를 해제한다.
 * 유지보수 중인 호스트는 이용 상태가 DISABLED이고, 행 작업 메뉴에 "유지 보수 모드 해제"가 생긴다.
 * 해제를 누르면 이용 상태가 ENABLED로 돌아온다.
 */
export async function exitMaintenanceMode(page: Page, testInfo: TestInfo, hostName: string): Promise<void> {
  await openComputeHostList(page);
  expect(await hostUsageState(page, hostName), `${hostName} 이용 상태(유지보수 중이면 DISABLED)`).toBe('disabled');

  const row = await findTableRow(page, hostName);
  await openRowAction(page, row, /^유지 보수 모드 해제$/);

  // 확인 팝업이 뜨는 경우에만 확인한다.
  const confirmDialog = page.locator('.ant-modal-confirm:visible, .ant-modal:visible').last();
  if (await confirmDialog.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true).catch(() => false)) {
    await confirmDialog.getByRole('button', { name: /^(확인|해제|예|OK)$/ }).last().click();
  }

  await expect.poll(async () => {
    await clickListRefresh(page);
    return hostUsageState(page, hostName);
  }, {
    timeout: 5 * 60_000,
    intervals: [3_000, 5_000, 10_000],
    message: `${hostName} 이용 상태가 ENABLED로 돌아오지 않았습니다.`,
  }).toBe('enabled');
  console.log(`[INT-CON-048] ${hostName} 유지보수 모드 해제 완료 (이용 상태 ENABLED)`);
  await captureStep(page, testInfo, 'INT-CON-048-09-maintenance-released');
}

/** 표의 데이터 행(빈 목록 안내 행 제외)과 첫 칸(인스턴스 이름)을 읽는다. */
async function readTableRows(table: Locator): Promise<{ row: Locator; name: string; text: string }[]> {
  const rows = table.locator('tbody tr.ant-table-row');
  const result: { row: Locator; name: string; text: string }[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    const name = (await row.locator('td').first().innerText({ timeout: 5_000 })).trim();
    const text = (await row.innerText({ timeout: 5_000 })).replace(/\s+/g, ' ').trim();
    if (name) result.push({ row, name, text });
  }
  return result;
}

/**
 * 사전 점검 결과의 "마이그레이션 가능" 표에서 VM마다 블록 마이그레이션 체크를 맞춘다.
 * 행의 첫 번째 "적용" 체크박스가 블록 마이그레이션 열이다. 디스크 오버 커밋은 건드리지 않는다.
 * 반환: { VM 이름: 블록 마이그레이션 적용 여부 }
 */
async function applyBlockMigration(
  modal: Locator,
  options: ReturnType<typeof maintenanceOptions>,
): Promise<Record<string, boolean>> {
  await expect(modal.getByText('사전 점검 결과', { exact: true }).first()).toBeVisible({ timeout: 60_000 });

  const unavailableTable = modal.locator('table').filter({ hasText: '마이그레이션 실패 사유' }).last();
  if (await unavailableTable.isVisible().catch(() => false)) {
    for (const { text } of await readTableRows(unavailableTable)) {
      console.warn(`[INT-CON-048] 마이그레이션 불가능: ${text}`);
    }
  }

  const availableTable = modal.locator('table').filter({ hasText: '블록 마이그레이션' }).last();
  await expect(availableTable).toBeVisible({ timeout: 20_000 });
  const available = await readTableRows(availableTable);
  if (available.length === 0) {
    throw new Error(`[INT-CON-048] ${options.sourceHost}에 마이그레이션 가능한 인스턴스가 없습니다.`);
  }
  warnMissingVms(options, available.map(vm => vm.name));

  const applied: Record<string, boolean> = {};
  for (const { row, name } of available) {
    const enabled = blockMigrationFor(options, name);
    const checkbox = row.locator('input[type="checkbox"]').first();
    if (await checkbox.isChecked() !== enabled) {
      await row.locator('.ant-checkbox-wrapper, .ant-checkbox').first().click();
    }
    if (enabled) await expect(checkbox).toBeChecked();
    else await expect(checkbox).not.toBeChecked();
    applied[name] = enabled;
  }
  console.log(`[INT-CON-048] 블록 마이그레이션 적용: ${Object.entries(applied).map(([name, on]) => `${name}=${on ? '체크' : '안 함'}`).join(', ')}`);
  return applied;
}

/**
 * 확인을 눌러 유지보수 모드를 실행하고 요청 결과를 검증한다.
 * 다중 마이그레이션과 같은 실행 API(maintenance-execution)를 쓰는 것으로 보고, 요청의 VM별 블록 마이그레이션 값도 확인한다.
 */
async function submitMaintenance(
  page: Page,
  modal: Locator,
  applied: Record<string, boolean>,
): Promise<{ name: string; status: string }[]> {
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/servers\/maintenance/.test(response.url())
  ), { timeout: 60_000 });

  await modal.getByRole('button', { name: '확인', exact: true }).last().click();
  const confirmDialog = page.locator('.ant-modal-confirm:visible, .ant-popconfirm:visible').last();
  if (await confirmDialog.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true).catch(() => false)) {
    await confirmDialog.getByRole('button', { name: /^(확인|예|OK)$/ }).last().click();
  }

  const response = await responsePromise;
  const vmList = (response.request().postDataJSON() as { vmList?: { vmName?: string; isBlockMigration?: boolean }[] } | null)?.vmList ?? [];
  const mismatched = vmList.filter(vm => vm.vmName && vm.vmName in applied && vm.isBlockMigration !== applied[vm.vmName]);
  if (mismatched.length > 0) {
    throw new Error(`[INT-CON-048] 요청의 블록 마이그레이션 값이 화면 설정과 다릅니다: ${JSON.stringify(mismatched)}`);
  }
  await assertContrabassResponse(response, '유지보수 모드 실행');
  const result = ((await response.json().catch(() => ({}))) as { data?: Record<string, unknown> }).data ?? {};
  console.log(`[INT-CON-048] 유지보수 모드 실행 요청 결과: ${JSON.stringify(result)}`);
  // 실패 VM이 있어도 여기서 멈추지 않는다. 성공한 VM 이동 확인·해제까지 진행한 뒤 마지막에 실패 처리한다.
  const failedVms = (Array.isArray(result.migrationFailVmList) ? result.migrationFailVmList : [])
    .map(vm => vm as { vmName?: string; vmStatus?: string })
    .map(vm => ({ name: vm.vmName ?? '(이름 없음)', status: vm.vmStatus ?? '-' }));
  for (const vm of failedVms) {
    console.warn(`[INT-CON-048] 마이그레이션 실패: ${vm.name} (상태 ${vm.status})`);
  }
  return failedVms;
}

/**
 * 이동 호스트 상세 > 마이그레이션 이력에서 VM마다 "유지보수 호스트 > 이동 호스트" 완료 이력을 기다린다.
 * 다른 프로젝트 VM은 인스턴스 목록에 안 보일 수 있어 호스트 이력으로 확인한다.
 */
async function waitForMigrationHistory(
  page: Page,
  testInfo: TestInfo,
  vmNames: readonly string[],
  sourceHost: string,
  targetHost: string,
): Promise<void> {
  await openComputeHostList(page);
  const hostRow = await findTableRow(page, targetHost);
  await hostRow.getByText(targetHost, { exact: true }).first().click();
  const historyTab = page.getByRole('tab', { name: '마이그레이션 이력', exact: true }).first();
  await expect(historyTab).toBeVisible({ timeout: 20_000 });
  await historyTab.click();
  await waitForContrabassListReady(page);

  const escape = (value: string) => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const route = new RegExp(`${escape(sourceHost)}\\s*>\\s*${escape(targetHost)}`);
  await expect.poll(async () => {
    const pending: string[] = [];
    for (const name of vmNames) {
      const row = page.locator('tbody tr').filter({ hasText: name }).filter({ hasText: route }).first();
      const text = (await row.innerText({ timeout: 2_000 }).catch(() => '')).replace(/\s+/g, ' ');
      if (/실패/.test(text)) throw new Error(`[INT-CON-048] ${name} 마이그레이션 실패: ${text}`);
      if (!/마이그레이션 완료/.test(text)) pending.push(`${name}: ${text || '이력 없음'}`);
    }
    if (pending.length > 0 && !await clickListRefresh(page)) await historyTab.click();
    return pending.length === 0 ? 'OK' : pending.join(' / ');
  }, {
    timeout: 15 * 60_000,
    intervals: [10_000, 15_000, 30_000],
    message: `${targetHost} 마이그레이션 이력에서 ${sourceHost} > ${targetHost} 완료 이력을 모두 찾지 못했습니다.`,
  }).toBe('OK');
  console.log(`[INT-CON-048] 마이그레이션 완료 확인: ${vmNames.join(', ')}`);
  await captureStep(page, testInfo, 'INT-CON-048-04-migration-history');
}

/**
 * INT-CON-048 호스트 유지보수 모드 진입 및 인스턴스 마이그레이션 확인.
 * 관리 > 호스트 > 컴퓨트 → 유지보수 호스트 작업 > 유지 보수 모드 실행 → 이동 호스트 선택 → 사전 점검
 * → "마이그레이션 가능" VM에 블록 마이그레이션 적용 → 확인 → 이동 호스트 이력으로 완료 확인
 * → 유지보수 호스트 DISABLED 확인 → 유지보수 모드 해제(ENABLED 복귀).
 */
export async function verifyHostMaintenanceMode(page: Page, testInfo: TestInfo): Promise<void> {
  const options = maintenanceOptions();
  const { sourceHost, targetHost, blockMode, perVm } = options;
  console.log(`[INT-CON-048] 유지보수 모드: ${sourceHost} → ${targetHost} / 블록 마이그레이션: ${blockMode}`);
  if (blockMode === 'each') {
    console.log(`[INT-CON-048] VM별 블록 마이그레이션: ${Object.entries(perVm).map(([name, on]) => `${name}=${on ? '체크' : '안 함'}`).join(', ')}`);
  }

  const modal = await step(1, 5, '유지보수 모드 창 열기', async () => {
    await openComputeHostList(page);
    // 이전 실행이 해제 전에 끝나 유지보수 모드로 남아 있으면 실행 메뉴가 없으므로 먼저 알려준다.
    if (await hostUsageState(page, sourceHost) === 'disabled') {
      throw new Error(`[INT-CON-048] ${sourceHost}가 이미 유지보수 모드(DISABLED)입니다. 행 작업에서 "유지 보수 모드 해제" 후 다시 실행하세요.`);
    }
    const sourceRow = await findTableRow(page, sourceHost);
    await openRowAction(page, sourceRow, /^유지 보수 모드 실행$/);
    const modal = await waitForCreateSurface(page, '유지 보수 모드');
    await expect(modal.getByText(sourceHost, { exact: true }).first()).toBeVisible({ timeout: 20_000 });
    await captureStep(page, testInfo, 'INT-CON-048-01-maintenance');
    detail({ source: sourceHost });
    return modal;
  });

  await step(2, 5, '이동 호스트 선택 및 사전 점검', async () => {
    await selectTargetHost(modal, targetHost);
    await modal.getByRole('button', { name: '사전 점검', exact: true }).last().click();
    await waitForContrabassListReady(page);
    await expect(modal.getByText('사전 점검 결과', { exact: true }).first()).toBeVisible({ timeout: 60_000 });
    await captureStep(page, testInfo, 'INT-CON-048-02-precheck');
    detail({ target: targetHost });
  });

  const applied = await step(3, 5, '블록 마이그레이션 설정', async () => {
    const applied = await applyBlockMigration(modal, options);
    await captureStep(page, testInfo, 'INT-CON-048-03-block-migration');
    detail({ block: blockMode });
    return applied;
  });

  // 확인을 누른 뒤에는 어떤 단계에서 실패해도 유지보수 모드 해제를 시도해 호스트를 원래대로 돌려놓는다.
  let failure: unknown;
  let failedVms: { name: string; status: string }[] = [];
  try {
    failedVms = await step(4, 5, '유지보수 모드 실행 및 마이그레이션 확인', async () => {
      const failed = await submitMaintenance(page, modal, applied);
      const failedNames = new Set(failed.map(vm => vm.name));
      const migratedVms = Object.keys(applied).filter(name => !failedNames.has(name));
      if (migratedVms.length > 0) {
        await waitForMigrationHistory(page, testInfo, migratedVms, sourceHost, targetHost);
      }
      await openComputeHostList(page);
      await expect.poll(() => hostUsageState(page, sourceHost), {
        timeout: 2 * 60_000,
        message: `${sourceHost} 이용 상태가 DISABLED(유지보수 모드)로 바뀌지 않았습니다.`,
      }).toBe('disabled');
      console.log(`[INT-CON-048] ${sourceHost} 유지보수 모드 진입 확인 (이용 상태 DISABLED)`);
      await captureStep(page, testInfo, 'INT-CON-048-05-maintenance-on');
      return failed;
    });
  } catch (error) {
    failure = error;
  }

  try {
    await step(5, 5, '유지보수 모드 해제', async () => {
      await openComputeHostList(page);
      if (await hostUsageState(page, sourceHost) === 'disabled') {
        await exitMaintenanceMode(page, testInfo, sourceHost);
      } else {
        console.log(`[INT-CON-048] ${sourceHost} 이용 상태가 DISABLED가 아니라 해제를 건너뜁니다.`);
      }
    });
  } catch (error) {
    console.error(`[INT-CON-048] 유지보수 모드 해제 실패(콘솔에서 직접 해제 필요): ${error instanceof Error ? error.message : String(error)}`);
    if (!failure) failure = error;
  }

  if (failure) throw failure;
  if (failedVms.length > 0) {
    throw new Error(`[INT-CON-048] 마이그레이션에 실패한 인스턴스가 있습니다: ${failedVms.map(vm => `${vm.name}(${vm.status})`).join(', ')}`);
  }
}
