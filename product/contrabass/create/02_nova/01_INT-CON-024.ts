import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep, runStep } from '../../../../common/utils/actions';
import { generateResourceName, getIdsEnv, IDS_KEYS, requireIdsEnv, saveIdsEnv, TEST_ENV } from '../../support/env';
import { openInstanceNetworkPicker, selectInstanceSegment } from '../../support/instance-create';
import { findInstanceRow, openInstanceListByMenu } from '../../support/nova-instance';
import { clickListRefresh } from '../../ui/menu';
import { applySearch, openRowAction, setTableRowChecked } from '../../ui/table';

/*
 * INT-CON-024 인스턴스 복제.
 * DHCP VM(014) 행 작업 "복제" → 고정 IP 추가(DHCP 세그먼트, 자동 할당) → 보안 그룹(사전조건 SG) → 복제.
 * 복제본 이름은 generateResourceName('vm-clone')으로 바꾼다. 화면 기본값 "{원본}_copy"는 원본 이름을 포함해서,
 * 목록 검색(포함 일치)으로 원본을 찾는 다른 Nova TC(020 등)가 복제본을 원본으로 잘못 잡기 때문이다.
 * - 개별 실행: 요청 후 그 자리에서 목록을 새로고침하며 복제본이 ACTIVE가 될 때까지 기다린다.
 * - 전체·Nova 전체 실행: 요청만 하고(01_INT-CON-024.spec.ts), Nova 마지막(16_INT-CON-024.spec.ts)에서 목록으로 판정한다.
 *   복제는 3~4분 걸려서 그동안 다른 Nova TC를 진행해 시간을 줄인다.
 */

/** 개별 실행: 복제본이 ACTIVE가 될 때까지 기다리는 최대 시간. */
const CLONE_WAIT_TIMEOUT_MS = 15 * 60_000;
/** 개별 실행용 TC 단계. spec에 직접 적으면 전체 실행 때 BLOCK으로 집계돼서 여기서 감싼다. */
export async function runInstanceCloneTc(page: Page, testInfo: TestInfo, title: string): Promise<void> {
  await runStep(title, async () => {
    await verifyInstanceCloneNow(page, testInfo);
  });
}

/** Nova 마지막 확인: 행은 있는데 아직 만들어지는 중이면 더 기다리는 시간. */
const CLONE_FINAL_WAIT_TIMEOUT_MS = 5 * 60_000;
const CLONE_POLL_INTERVAL_MS = 15_000;

/** 런처 02_nova > 복제 관련 설정(CLONE_CONSISTENT_SNAPSHOT). 'false'일 때만 끄고, 미설정이면 화면 기본값(ON). */
function wantsConsistentSnapshot(): boolean {
  return process.env.CLONE_CONSISTENT_SNAPSHOT?.trim().toLowerCase() !== 'false';
}

/** 하단 "일관성 보장 스냅샷 허용" 스위치를 설정값에 맞춘다. */
async function setConsistentSnapshot(page: Page, enabled: boolean): Promise<void> {
  const toggle = page.locator('div')
    .filter({ has: page.getByRole('heading', { name: '일관성 보장 스냅샷 허용', exact: true }) })
    .filter({ has: page.getByRole('switch') })
    .last()
    .getByRole('switch')
    .first();
  await expect(toggle, '일관성 보장 스냅샷 허용 스위치').toBeVisible({ timeout: 10_000 });
  const checked = await toggle.getAttribute('aria-checked') === 'true';
  if (checked !== enabled) await toggle.click();
  await expect(toggle).toHaveAttribute('aria-checked', String(enabled));
}

export function isIndividualCloneRun(): boolean {
  return process.env.PW_INDIVIDUAL_SCENARIO === '1';
}

/** 복제는 모달이 아니라 "인스턴스 복제" 페이지다(컴퓨트 / 인스턴스 / 인스턴스 복제). */
function clonePageHeading(page: Page): Locator {
  return page.getByRole('heading', { name: '인스턴스 복제', exact: true }).first();
}

/** 오른쪽 "복제 인스턴스" 영역. 왼쪽 "원본 인스턴스"에도 같은 세그먼트·보안 그룹 이름이 있어서 영역을 좁혀 본다. */
function cloneSection(page: Page): Locator {
  return page.locator('div')
    .filter({ has: page.getByRole('heading', { name: '복제 인스턴스', exact: true }) })
    .filter({ has: page.getByRole('button', { name: '고정 IP 추가' }) })
    .last();
}

/** 복제 인스턴스 영역의 항목(이름, VPC, 보안 그룹 등) 한 줄. */
function cloneItem(page: Page, label: string): Locator {
  return cloneSection(page).getByRole('listitem').filter({ hasText: label }).first();
}

/** 이름 옆 "설정" → "복제 인스턴스 설정" 창의 이름 입력 → "수정". */
async function renameClone(page: Page, name: string): Promise<void> {
  const nameItem = cloneItem(page, '이름');
  await nameItem.getByRole('button', { name: '설정', exact: true }).click();
  const editor = page.locator('.ant-modal, [role="dialog"]')
    .filter({ visible: true })
    .filter({ has: page.getByRole('button', { name: '수정', exact: true }) })
    .last();
  await expect(editor, '복제 이름 설정 창').toBeVisible({ timeout: 15_000 });
  const input = editor.getByRole('textbox').first();
  await input.fill(name);
  await expect(input).toHaveValue(name);
  await editor.getByRole('button', { name: '수정', exact: true }).click();
  await expect(editor).toBeHidden({ timeout: 15_000 });
  await expect(nameItem.getByText(name, { exact: true }).first(), '복제 이름이 바뀌어야 합니다.')
    .toBeVisible({ timeout: 10_000 });
}

async function addCloneSegment(page: Page, networkName: string): Promise<void> {
  await openInstanceNetworkPicker(page);
  const picker = page.locator('.ant-modal, .ant-drawer, [role="dialog"]')
    .filter({ visible: true })
    .filter({ hasText: '세그먼트 선택' })
    .last();
  await expect(picker, '세그먼트 선택 창').toBeVisible({ timeout: 15_000 });
  const automatic = picker.getByRole('radio', { name: /세그먼트 내 자동 할당/ }).first();
  if (!await automatic.isChecked().catch(() => false)) await automatic.check();
  await selectInstanceSegment(picker, networkName);
  await picker.getByRole('button', { name: /^(추가|Add)$/i }).last().click();
  await expect(picker).toBeHidden({ timeout: 30_000 });
  await expect(
    cloneItem(page, 'VPC').getByRole('row').filter({ hasText: networkName }).first(),
    'VPC 표에 DHCP 세그먼트가 추가되어야 합니다.',
  ).toBeVisible({ timeout: 15_000 });
}

/** 보안 그룹 설정 창은 검색창 없이 페이지로 나뉘어 있어서 다음 페이지로 넘기며 찾는다. */
async function selectCloneSecurityGroup(page: Page, securityGroupName: string): Promise<void> {
  const securityItem = cloneItem(page, '보안 그룹');
  await securityItem.getByRole('button', { name: '설정', exact: true }).click();
  const picker = page.locator('.ant-modal, .ant-drawer, [role="dialog"]')
    .filter({ visible: true })
    .filter({ hasText: '보안 그룹' })
    .filter({ has: page.getByRole('button', { name: /^(확인|OK)$/i }) })
    .last();
  await expect(picker, '보안 그룹 설정 창').toBeVisible({ timeout: 15_000 });

  const row = picker.getByRole('row').filter({ has: page.getByText(securityGroupName, { exact: true }) }).first();
  for (let pageIndex = 1; pageIndex <= 20; pageIndex += 1) {
    if (await row.isVisible().catch(() => false)) break;
    const next = picker.locator('.ant-pagination-next').first();
    const disabled = await next.getAttribute('aria-disabled').catch(() => 'true') === 'true'
      || /disabled/.test(await next.getAttribute('class').catch(() => '') ?? '');
    if (disabled) break;
    await next.click();
    await page.waitForTimeout(500);
  }
  await expect(row, `보안 그룹 ${securityGroupName}이 목록에 있어야 합니다.`).toBeVisible({ timeout: 5_000 });
  await setTableRowChecked(row, true);
  await picker.getByRole('button', { name: /^(확인|OK)$/i }).last().click();
  await expect(picker).toBeHidden({ timeout: 15_000 });
  await expect(securityItem.getByText(securityGroupName).first(), '보안 그룹이 복제 설정에 반영되어야 합니다.')
    .toBeVisible({ timeout: 10_000 });
}

/** 복제 요청. 복제본 이름을 ids.env에 저장하고 돌려준다. */
export async function requestInstanceClone(page: Page, testInfo: TestInfo, total: number): Promise<string> {
  const sourceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);

  await step(1, total, '복제 화면 열기', async () => {
    detail({ source: sourceName, project: TEST_ENV.projectName });
    const row = await findInstanceRow(page, sourceName);
    await expect(row).toContainText(/ACTIVE|활성/i);
    await openRowAction(page, row, /^복제$/);
    await expect(clonePageHeading(page), '인스턴스 복제 화면').toBeVisible({ timeout: 30_000 });
    await expect(cloneSection(page), '복제 인스턴스 영역').toBeVisible({ timeout: 15_000 });
  });

  const cloneName = await step(2, total, '복제 설정 입력', async () => {
    const name = generateResourceName('vm-clone');
    await renameClone(page, name);
    await addCloneSegment(page, networkName);
    await selectCloneSecurityGroup(page, securityGroupName);
    const consistent = wantsConsistentSnapshot();
    await setConsistentSnapshot(page, consistent);
    detail({
      name,
      network: networkName,
      securityGroup: securityGroupName,
      consistentSnapshot: consistent ? 'ON' : 'OFF',
    });
    await captureStep(page, testInfo, 'INT-CON-024-clone-form');
    return name;
  });

  await step(3, total, '복제 요청', async () => {
    await page.getByRole('button', { name: '복제', exact: true }).last().click();
    // 확인 팝업이 뜨는 환경이면 확인을 누른다(스크린샷 기준으로는 바로 요청됨).
    const confirm = page.locator('.ant-modal, .ant-popconfirm, [role="dialog"]').filter({ visible: true })
      .getByRole('button', { name: /^(확인|OK)$/i }).last();
    if (await confirm.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true, () => false)) await confirm.click();
    await expect(clonePageHeading(page), '복제 요청 후 인스턴스 복제 화면을 벗어나야 합니다.').toBeHidden({ timeout: 60_000 });
    saveIdsEnv(IDS_KEYS.CLONE_INSTANCE_NAME, cloneName);
    detail({ requested: cloneName });
  });

  return cloneName;
}

/** 인스턴스 목록으로 가서 복제본 이름으로 한 번 검색한다. */
async function searchCloneInList(page: Page, cloneName: string): Promise<void> {
  await openInstanceListByMenu(page);
  await applySearch(page, cloneName);
}

/**
 * 검색해 둔 목록을 새로고침만 하고 복제본 행을 본다. 없으면 undefined.
 * 목록 화면을 벗어났거나(세션 재로그인 등) 검색어가 비었으면 그때만 다시 검색한다.
 */
async function readCloneRow(page: Page, cloneName: string): Promise<Locator | undefined> {
  if (!new URL(page.url()).pathname.endsWith('/contrabass/compute/instance')) {
    await searchCloneInList(page, cloneName);
  }
  await clickListRefresh(page).catch(() => false);
  const row = page.locator('tbody tr').filter({ hasText: cloneName }).first();
  if (await row.waitFor({ state: 'visible', timeout: 5_000 }).then(() => true, () => false)) return row;

  // 새로고침으로 검색 조건(목록 위 태그)이 풀렸을 때만 다시 검색된다. 태그가 그대로면 applySearch는 아무것도 안 한다.
  await applySearch(page, cloneName);
  if (await row.waitFor({ state: 'visible', timeout: 3_000 }).then(() => true, () => false)) return row;
  return undefined;
}

/**
 * 복제본이 목록에 ACTIVE로 보일 때까지 새로고침하며 기다린다.
 * requireRowAtStart: Nova 마지막 확인처럼 처음 조회에 행이 없으면 바로 실패한다.
 */
async function waitForCloneActive(
  page: Page,
  cloneName: string,
  timeout: number,
  requireRowAtStart: boolean,
): Promise<Locator> {
  const deadline = Date.now() + timeout;
  let lastText = '';
  // 검색은 처음 한 번만 하고, 이후에는 새로고침만 반복한다.
  await searchCloneInList(page, cloneName);
  for (let attempt = 1; ; attempt += 1) {
    const row = await readCloneRow(page, cloneName);
    if (!row && requireRowAtStart && attempt === 1) {
      throw new Error(`인스턴스 목록에 복제본 ${cloneName}이 없습니다.`);
    }
    if (row) {
      const text = (await row.innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
      if (text !== lastText) console.log(`[INT-CON-024] 복제본 상태: ${text.slice(0, 160)}`);
      lastText = text;
      if (/\bERROR\b|오류/i.test(text)) throw new Error(`복제본 ${cloneName}이 ERROR 상태입니다: ${text.slice(0, 160)}`);
      if (/\bACTIVE\b/i.test(text) && /\bRUNNING\b/i.test(text)) return row;
    }
    if (Date.now() >= deadline) {
      throw new Error(
        `복제본 ${cloneName}이 ${Math.round(timeout / 60_000)}분 안에 ACTIVE가 되지 않았습니다. 마지막 행: ${lastText || '(목록에 없음)'}`,
      );
    }
    await page.waitForTimeout(CLONE_POLL_INTERVAL_MS);
  }
}

/** 개별 실행: 요청 후 그 자리에서 복제본 ACTIVE까지 확인. */
export async function verifyInstanceCloneNow(page: Page, testInfo: TestInfo): Promise<void> {
  const cloneName = await requestInstanceClone(page, testInfo, 4);
  await step(4, 4, '복제본 생성 확인', async () => {
    await waitForCloneActive(page, cloneName, CLONE_WAIT_TIMEOUT_MS, false);
    detail({ clone: cloneName, result: 'ACTIVE' });
    await captureStep(page, testInfo, 'INT-CON-024-clone-active');
  });
}

/** Nova 마지막 확인: 목록에 복제본이 없으면 실패, 있으면 ACTIVE 확인. */
export async function verifyRequestedInstanceClone(page: Page, testInfo: TestInfo): Promise<void> {
  await step(1, 1, '복제본 생성 확인', async () => {
    const cloneName = getIdsEnv(IDS_KEYS.CLONE_INSTANCE_NAME);
    if (!cloneName) {
      throw new Error('복제 요청 기록이 없습니다. 앞선 INT-CON-024 복제 요청이 실패했는지 확인하세요.');
    }
    // ids.env는 이전 회차 값도 읽히므로, 이번 실행(같은 RUN_STAMP)에서 요청한 이름인지 확인한다(요청 실패 시 옛 복제본으로 PASS 방지).
    const expected = generateResourceName('vm-clone');
    if (cloneName !== expected) {
      throw new Error(
        `이번 실행의 복제 요청 기록이 없습니다(기록: ${cloneName}, 기대: ${expected}). 앞선 INT-CON-024 복제 요청을 확인하세요.`,
      );
    }
    await waitForCloneActive(page, cloneName, CLONE_FINAL_WAIT_TIMEOUT_MS, true);
    detail({ clone: cloneName, result: 'ACTIVE' });
    await captureStep(page, testInfo, 'INT-CON-024-clone-active');
  });
}
