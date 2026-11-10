import { expect, type Page, type TestInfo } from '@playwright/test';

import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { waitForContrabassListReady } from '../../ui/screen';
import { clickListRefresh } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';
import { hostUsageState, openComputeHostList } from './06_INT-CON-048';

const STEP_TOTAL = 4;
const USAGE_STATE_ACTION = /^이용\s*상태\s*변경$/;
const OPTIMAL_PLACEMENT = /^최적\s*배치$/;

/*
 * 런처(npm test)에서 고른 값.
 * - PW_DISABLE_HOST: 비활성화할 호스트(ENABLED·UP 호스트 중 호스트 그룹에 속한 것)
 * - PW_DISABLE_HOST_GROUP: 그 호스트가 속한 호스트 그룹(최적 배치 화면을 열 그룹)
 */
function selectedHost(): { hostName: string; groupName: string } {
  const hostName = process.env.PW_DISABLE_HOST?.trim();
  const groupName = process.env.PW_DISABLE_HOST_GROUP?.trim();
  if (!hostName || !groupName) {
    throw new Error('비활성화할 호스트와 호스트 그룹이 없습니다. npm test 런처에서 INT-CON-063을 실행해 호스트를 선택하세요.');
  }
  return { hostName, groupName };
}

/** 호스트 행 작업 "이용 상태 변경" → 확인 팝업 → 이용 상태가 바뀔 때까지 기다린다. */
async function changeHostUsageState(page: Page, hostName: string, expected: 'enabled' | 'disabled'): Promise<void> {
  await openComputeHostList(page);
  await openRowAction(page, await findTableRow(page, hostName), USAGE_STATE_ACTION);

  const confirmDialog = page.locator('.ant-modal-confirm:visible, .ant-modal:visible').last();
  await expect(confirmDialog, '이용 상태 변경 확인 팝업').toBeVisible({ timeout: 15_000 });
  await expect(confirmDialog).toContainText(hostName);
  if (expected === 'disabled') await expect(confirmDialog).toContainText(/비활성화/);
  await confirmDialog.getByRole('button', { name: /^확인$/ }).last().click();
  await expect(confirmDialog).toBeHidden({ timeout: 30_000 });

  await expect.poll(async () => {
    await clickListRefresh(page);
    return hostUsageState(page, hostName);
  }, {
    timeout: 5 * 60_000,
    intervals: [3_000, 5_000, 10_000],
    message: `${hostName} 이용 상태가 ${expected.toUpperCase()}로 바뀌지 않았습니다.`,
  }).toBe(expected);
}

/**
 * 관리 > 호스트 그룹 → 그룹 행의 "호스트" 열에 비활성화한 호스트가 들어 있는지 확인 → 행 작업 "최적 배치" → 최적 배치 화면을 연다.
 * 그룹 생성·호스트 추가는 다른 사용자 환경에 영향이 커서 자동으로 하지 않는다. 없으면 안내 문구로 실패한다.
 */
async function openOptimalPlacement(page: Page, groupName: string, hostName: string): Promise<void> {
  await openMenuGroup(page, '관리');
  await clickMenuItem(page, '호스트 그룹');
  await waitForContrabassListReady(page);
  const groupRow = await findTableRow(page, groupName).catch(() => undefined);
  if (!groupRow) {
    throw new Error(`호스트 그룹 ${groupName}이(가) 목록에 없습니다. 관리 > 호스트 그룹에서 그룹을 먼저 만들고 호스트를 추가한 뒤 다시 실행하세요.`);
  }
  const groupText = (await groupRow.innerText({ timeout: 10_000 })).replace(/\s+/g, ' ');
  const escapedHost = hostName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  if (!new RegExp(`(^|[\\s,])${escapedHost}(?=[\\s,]|$)`).test(groupText)) {
    throw new Error(`호스트 ${hostName}이(가) 호스트 그룹 ${groupName}에 없습니다(그룹 행: ${groupText}). 관리 > 호스트 그룹에서 호스트를 그룹에 추가한 뒤 다시 실행하세요.`);
  }
  detail({ groupHosts: groupText });
  await openRowAction(page, groupRow, OPTIMAL_PLACEMENT);
  await waitForCreateSurface(page, /최적\s*배치/);
  await expect(page.getByText(/최적\s*배치\s*제안/).first()).toBeVisible({ timeout: 20_000 });
  await waitForContrabassListReady(page);
}

/** 최적 배치 화면 "호스트" 표(제목 "호스트 이름")의 호스트 이름을 읽는다. */
async function readOptimalPlacementHosts(page: Page): Promise<string[]> {
  const table = page.locator('.ant-table-wrapper')
    .filter({ has: page.getByText(/^\s*호스트 이름\s*$/) })
    .first();
  const rows = table.locator('tbody tr.ant-table-row');
  await expect(rows.first(), '최적 배치 화면의 호스트 표').toBeVisible({ timeout: 20_000 });
  const names: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const name = (await rows.nth(index).locator('td').first().innerText({ timeout: 5_000 })).trim();
    if (name) names.push(name);
  }
  return names;
}

/**
 * INT-CON-063 최적 배치 가용 호스트(Enable & UP) 필터링 확인.
 * 런처에서 고른 호스트를 이용 상태 변경으로 비활성화 → 그 호스트 그룹의 최적 배치 화면 →
 * "호스트" 표에 비활성화한 호스트가 없으면 PASS. 성공·실패와 관계없이 마지막에 호스트를 다시 활성화한다.
 */
export async function verifyOptimalPlacementHostFilter(page: Page, testInfo: TestInfo): Promise<void> {
  const { hostName, groupName } = selectedHost();

  await step(1, STEP_TOTAL, '호스트 비활성화', async () => {
    detail({ host: hostName, group: groupName });
    await openComputeHostList(page);
    const state = await hostUsageState(page, hostName);
    if (state !== 'enabled') {
      throw new Error(`${hostName} 이용 상태가 ENABLED가 아닙니다(${state}). 다른 사람이 쓰는 중일 수 있어 진행하지 않습니다.`);
    }
    await changeHostUsageState(page, hostName, 'disabled');
    await captureStep(page, testInfo, 'INT-CON-063-01-host-disabled');
  });

  let failure: unknown;
  try {
    await step(2, STEP_TOTAL, '호스트 그룹 확인 및 최적 배치 화면 진입', async () => {
      await openOptimalPlacement(page, groupName, hostName);
      await captureStep(page, testInfo, 'INT-CON-063-02-optimal-placement');
    });

    await step(3, STEP_TOTAL, '비활성화 호스트 제외 확인', async () => {
      const hosts = await readOptimalPlacementHosts(page);
      detail({ hosts: hosts.join(', '), disabled: hostName });
      expect(hosts, `비활성화한 호스트 ${hostName}가 최적 배치 호스트 목록에 표시되면 안 됩니다.`).not.toContain(hostName);
      await captureStep(page, testInfo, 'INT-CON-063-03-host-excluded');
    });
  } catch (error) {
    failure = error;
  }

  // 비활성화한 호스트는 결과와 관계없이 원래대로 돌려놓는다. 복구 실패는 앞 단계 실패를 가리지 않게 로그만 남긴다.
  try {
    await step(4, STEP_TOTAL, '호스트 다시 활성화', async () => {
      await changeHostUsageState(page, hostName, 'enabled');
      await captureStep(page, testInfo, 'INT-CON-063-04-host-enabled');
    });
  } catch (error) {
    if (!failure) throw error;
    console.error(`[INT-CON-063] ${hostName} 다시 활성화 실패. 콘솔에서 직접 ENABLED로 바꿔 주세요: ${error instanceof Error ? error.message : String(error)}`);
  }
  if (failure) throw failure;
}
