import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep, runStep } from '../../../../common/utils/actions';
import { generateResourceName, getIdsEnv, IDS_KEYS, requireIdsEnv, saveIdsEnv, TEST_ENV } from '../../support/env';
import { openInstanceNetworkPicker, selectInstanceSegment } from '../../support/instance-create';
import { findInstanceRow, openInstanceListByMenu } from '../../support/nova-instance';
import { clickListRefresh, CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { waitForContrabassListReady } from '../../ui/screen';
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
  await editCloneField(page, '이름', name);
}

/**
 * 복제 화면의 항목(이름·설명) 옆 "설정" → "복제 인스턴스 설정" 창 입력 → "수정".
 * 설명 기본값 "{원본}의 복제 인스턴스"도 원본 이름을 포함해서, 원본을 이름으로 찾는 목록 검색(포함 일치)에
 * 복제본 행이 같이 걸린다(2026-11-17 024 6단계·다른 Nova TC 영향). 그래서 설명도 원본 이름 없이 바꾼다.
 */
async function editCloneField(page: Page, label: '이름' | '설명', value: string): Promise<void> {
  const item = cloneItem(page, label);
  await item.getByRole('button', { name: '설정', exact: true }).click();
  const editor = page.locator('.ant-modal, [role="dialog"]')
    .filter({ visible: true })
    .filter({ has: page.getByRole('button', { name: '수정', exact: true }) })
    .last();
  await expect(editor, `복제 ${label} 설정 창`).toBeVisible({ timeout: 15_000 });
  const input = editor.getByRole('textbox').first();
  await input.fill(value);
  await expect(input).toHaveValue(value);
  await editor.getByRole('button', { name: '수정', exact: true }).click();
  await expect(editor).toBeHidden({ timeout: 15_000 });
  await expect(item.getByText(value, { exact: true }).first(), `복제 ${label}이(가) 바뀌어야 합니다.`)
    .toBeVisible({ timeout: 10_000 });
}

/** 원본 이름이 들어가지 않는 복제본 설명. */
const CLONE_DESCRIPTION = 'INT-CON-024 복제 인스턴스';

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
  // 이 창의 페이지 이동 버튼은 ant 페이지네이션이 아니라 아이콘 이름("keyboard_arrow_right") 버튼이다(2026-11-17 확인).
  // .or(.ant-pagination-next)로 묶으면 숨은 ant 요소가 먼저 잡혀 넘기지 못했다(2026-11-17 17:10) → 아이콘 버튼만 쓴다.
  const next = picker.getByRole('button', { name: 'keyboard_arrow_right', exact: true }).first();
  const currentPage = picker.getByRole('spinbutton').first();
  for (let pageIndex = 1; pageIndex <= 20; pageIndex += 1) {
    if (await row.isVisible().catch(() => false)) break;
    if (!await next.isVisible().catch(() => false)) {
      console.log(`[INT-CON-024] 보안 그룹 창 다음 페이지 버튼이 보이지 않습니다(${pageIndex}페이지).`);
      break;
    }
    if (await next.isDisabled().catch(() => true)) break;
    const before = await currentPage.inputValue().catch(() => '');
    await next.click();
    // 페이지 번호가 바뀌고 표가 다시 그려질 때까지 기다린다.
    await expect.poll(() => currentPage.inputValue().catch(() => ''), { timeout: 5_000 }).not.toBe(before).catch(() => undefined);
    await page.waitForTimeout(300);
  }
  await expect(row, `보안 그룹 ${securityGroupName}이 목록에 있어야 합니다.`).toBeVisible({ timeout: 5_000 });
  await setTableRowChecked(row, true);
  await picker.getByRole('button', { name: /^(확인|OK)$/i }).last().click();
  await expect(picker).toBeHidden({ timeout: 15_000 });
  await expect(securityItem.getByText(securityGroupName).first(), '보안 그룹이 복제 설정에 반영되어야 합니다.')
    .toBeVisible({ timeout: 10_000 });
}

/*
 * 복제 작업용 임시 볼륨 그룹(사용자 확인 2026-11-17).
 * 요청하면 스토리지 > 볼륨 그룹에 "VG-REPL-{원본 VM ID 앞 8자리}-…"(설명 "{원본 VM ID}-Replicate")가 생기고,
 * 그 안에 볼륨 그룹 스냅샷 "VGS-REPL-…"이 만들어진다. 복제본이 생기면 스냅샷 → 그룹 순서로 지워진다.
 * 스냅샷을 먼저 지워야 그룹을 지울 수 있으므로, 그룹이 사라졌는지만 보면 정리 완료로 본다.
 */
const REPLICATION_GROUP_APPEAR_TIMEOUT_MS = 3 * 60_000;
/** 복제본 ACTIVE 뒤 정리 확인 전 유예 시간, 그 뒤 최대 대기 시간. */
const REPLICATION_GROUP_CLEANUP_GRACE_MS = 60_000;
const REPLICATION_GROUP_CLEANUP_TIMEOUT_MS = 10 * 60_000;
const REPLICATION_GROUP_CLEANUP_POLL_INTERVAL_MS = 20_000;
const REPLICATION_GROUP_POLL_INTERVAL_MS = 10_000;

/** 원본 VM 상세 주소(/contrabass/compute/instance/{ID})에서 VM ID를 읽는다. 끝나면 목록 화면에 있지 않을 수 있다. */
async function readSourceInstanceId(page: Page, sourceName: string): Promise<string> {
  await findInstanceRow(page, sourceName);
  // 검색 결과에 이름이 비슷한 다른 행이 섞여도, 이름 칸이 정확히 같은 행만 고른다.
  const row = page.locator('tbody tr')
    .filter({ has: page.getByText(sourceName, { exact: true }) })
    .first();
  await expect(row, `원본 인스턴스 ${sourceName} 행`).toBeVisible({ timeout: 15_000 });
  await row.getByText(sourceName, { exact: true }).first().click();
  await page.waitForURL(/\/contrabass\/compute\/instance\/[0-9a-f-]{36}/i, { timeout: 30_000 });
  const id = new URL(page.url()).pathname.match(/\/instance\/([0-9a-f-]{36})/i)?.[1];
  if (!id) throw new Error(`원본 인스턴스 ${sourceName}의 ID를 상세 주소에서 읽지 못했습니다: ${page.url()}`);
  return id.toLowerCase();
}

function replicationGroupPrefix(sourceId: string): string {
  return `VG-REPL-${sourceId.slice(0, 8)}`;
}

/** 볼륨 그룹 목록에서 이 원본 VM의 복제용 그룹 행(이름 앞부분 + 설명의 VM ID). 없으면 undefined. */
async function readReplicationGroupRow(page: Page, sourceId: string, searched: boolean): Promise<Locator | undefined> {
  if (!searched || !new URL(page.url()).pathname.endsWith(CONTRABASS_MENU.volumeGroup.pathPrefix)) {
    await openContrabassMenuList(page, CONTRABASS_MENU.volumeGroup);
    await applySearch(page, replicationGroupPrefix(sourceId));
  } else {
    await clickListRefresh(page).catch(() => false);
    // 새로고침으로 검색 조건이 풀렸을 때만 다시 검색된다.
    await applySearch(page, replicationGroupPrefix(sourceId));
  }
  const row = page.locator('tbody tr')
    .filter({ hasText: replicationGroupPrefix(sourceId) })
    .filter({ hasText: `${sourceId}-Replicate` })
    .first();
  return await row.waitFor({ state: 'visible', timeout: 5_000 }).then(() => row, () => undefined);
}

/** 복제 요청 직후: 복제용 볼륨 그룹이 생겼는지 확인(복제 작업 시작 증거). */
async function expectReplicationGroupCreated(page: Page, testInfo: TestInfo, sourceId: string): Promise<void> {
  const deadline = Date.now() + REPLICATION_GROUP_APPEAR_TIMEOUT_MS;
  for (let attempt = 0; ; attempt += 1) {
    const row = await readReplicationGroupRow(page, sourceId, attempt > 0);
    if (row) {
      const text = (await row.innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
      detail({ volumeGroup: text.split(' ')[0], sourceId });
      console.log(`[INT-CON-024] 복제용 볼륨 그룹: ${text.slice(0, 160)}`);
      await captureStep(page, testInfo, 'INT-CON-024-replication-group');
      return;
    }
    if (Date.now() >= deadline) {
      throw new Error(
        `복제 요청 후 ${REPLICATION_GROUP_APPEAR_TIMEOUT_MS / 60_000}분 안에 볼륨 그룹 ${replicationGroupPrefix(sourceId)}-…(설명 ${sourceId}-Replicate)이 생기지 않았습니다.\n`
        + '[복제 단계 점검] 안 된 항목\n - 1단계 볼륨 그룹 생성: 안 됨 (이후 단계 진행 안 됨)',
      );
    }
    await page.waitForTimeout(REPLICATION_GROUP_POLL_INTERVAL_MS);
  }
}

/**
 * 볼륨 그룹 목록을 페이지 새로고침으로 다시 불러와 검색한 뒤 복제용 그룹 행을 본다.
 * 목록 위 새로고침 버튼만으로는 삭제된 그룹이 계속 보이는 경우가 있었다(2026-11-17, 실제로는 삭제됨).
 */
async function readReplicationGroupRowFresh(page: Page, sourceId: string): Promise<Locator | undefined> {
  if (new URL(page.url()).pathname.endsWith(CONTRABASS_MENU.volumeGroup.pathPrefix)) {
    await page.reload();
    await waitForContrabassListReady(page).catch(() => undefined);
  }
  return readReplicationGroupRow(page, sourceId, false);
}

/** 복제본 생성 뒤: 복제용 볼륨 그룹이 지워졌는지 확인(그룹 스냅샷 → 그룹 순서로 정리됨). */
async function expectReplicationGroupCleaned(page: Page, testInfo: TestInfo, sourceId: string): Promise<void> {
  // 정리는 복제본이 ACTIVE가 된 뒤 조금 지나서 시작되므로 바로 보지 않고 유예 시간을 둔다.
  await page.waitForTimeout(REPLICATION_GROUP_CLEANUP_GRACE_MS);
  const deadline = Date.now() + REPLICATION_GROUP_CLEANUP_TIMEOUT_MS;
  let lastText = '';
  for (;;) {
    const row = await readReplicationGroupRowFresh(page, sourceId);
    if (!row) {
      detail({ volumeGroup: `${replicationGroupPrefix(sourceId)}-…`, result: '정리됨(목록에 없음)' });
      await captureStep(page, testInfo, 'INT-CON-024-replication-cleaned');
      return;
    }
    const text = (await row.innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
    if (text !== lastText) console.log(`[INT-CON-024] 복제용 볼륨 그룹 정리 대기: ${text.slice(0, 160)}`);
    lastText = text;
    if (Date.now() >= deadline) {
      // 그룹 상세의 볼륨 그룹 스냅샷 탭까지 보고 무엇이 남았는지 함께 남긴다.
      const summary = await describeReplicationFailure(page, testInfo, sourceId, 'cleanup');
      console.log(`[INT-CON-024]\n${summary}`);
      detail({ replicationCheck: summary.split('\n').slice(1).join(' / ') || summary });
      throw new Error(
        `복제본 생성 후 ${(REPLICATION_GROUP_CLEANUP_GRACE_MS + REPLICATION_GROUP_CLEANUP_TIMEOUT_MS) / 60_000}분 안에 복제 임시 자원이 정리되지 않았습니다.\n${summary}`,
      );
    }
    await page.waitForTimeout(REPLICATION_GROUP_CLEANUP_POLL_INTERVAL_MS);
  }
}

type ReplicationResource = { name: string; status: string };
type ReplicationState = { group?: ReplicationResource; snapshots: ReplicationResource[] };

const RESOURCE_STATUS = /\b(AVAILABLE|CREATING|DELETING|ERROR[_A-Z]*|IN-USE|UPDATING)\b/i;

function readResource(text: string, pattern: RegExp): ReplicationResource {
  const clean = text.replace(/\s+/g, ' ').trim();
  return {
    name: clean.match(pattern)?.[0] ?? clean.slice(0, 40),
    status: clean.match(RESOURCE_STATUS)?.[0]?.toUpperCase() ?? '상태 미확인',
  };
}

/** 복제용 볼륨 그룹과 그 상세의 "볼륨 그룹 스냅샷" 탭을 읽는다(캡처 포함). */
async function readReplicationState(page: Page, testInfo: TestInfo, sourceId: string): Promise<ReplicationState> {
  const row = await readReplicationGroupRow(page, sourceId, false);
  if (!row) return { snapshots: [] };
  const group = readResource(await row.innerText().catch(() => ''), /VG-REPL-[\w-]+/);
  await captureStep(page, testInfo, 'INT-CON-024-leftover-volume-group');

  await row.getByText(group.name, { exact: true }).first().click();
  const snapshotTab = page.getByRole('tab', { name: '볼륨 그룹 스냅샷', exact: true }).first();
  await expect(snapshotTab).toBeVisible({ timeout: 20_000 });
  await snapshotTab.click();
  await waitForContrabassListReady(page).catch(() => undefined);
  const snapshots = (await page.locator('tbody tr').filter({ hasText: 'VGS-REPL-' }).allInnerTexts())
    .map(text => readResource(text, /VGS-REPL-[\w-]+/));
  await captureStep(page, testInfo, 'INT-CON-024-leftover-group-snapshot');
  return { group, snapshots };
}

/**
 * 복제 순서도 기준으로 "안 된 항목"만 정리한다(포탈에서 보이는 1·3·7단계와 정리 단계).
 * failedAt: 'clone' = 복제본이 ACTIVE가 안 됨, 'cleanup' = 복제본은 됐는데 임시 자원이 안 지워짐.
 * 조사 자체가 실패해도 예외는 내지 않고 그 사실을 적는다.
 */
async function describeReplicationFailure(
  page: Page,
  testInfo: TestInfo,
  sourceId: string,
  failedAt: 'clone' | 'cleanup',
): Promise<string> {
  let state: ReplicationState;
  try {
    state = await readReplicationState(page, testInfo, sourceId);
  } catch (error) {
    return `[복제 단계 점검] 임시 자원 조사 실패: ${error instanceof Error ? error.message.split('\n')[0] : String(error)}`;
  }
  return formatReplicationFailure(state, sourceId, failedAt);
}

/** 조사 결과를 "안 된 항목" 목록 문장으로 만든다(화면 조작 없음). */
export function formatReplicationFailure(
  state: ReplicationState,
  sourceId: string,
  failedAt: 'clone' | 'cleanup',
): string {
  const { group, snapshots } = state;
  const snapshot = snapshots[0];
  const lines: string[] = [];

  if (failedAt === 'clone') {
    if (!group) {
      lines.push(`1단계 볼륨 그룹 생성: 안 됨 (${replicationGroupPrefix(sourceId)}-… 없음)`);
      lines.push('3단계 볼륨 그룹 스냅샷 생성: 안 됨');
    } else if (!snapshot) {
      lines.push(`3단계 볼륨 그룹 스냅샷 생성: 안 됨 (볼륨 그룹 ${group.name} ${group.status}, 스냅샷 없음)`);
    } else if (snapshot.status !== 'AVAILABLE') {
      lines.push(`3단계 볼륨 그룹 스냅샷 생성: 완료 안 됨 (${snapshot.name} ${snapshot.status})`);
    }
    if (snapshot?.status === 'AVAILABLE') {
      lines.push('4~6단계 볼륨 스냅샷·볼륨 생성·타입 변경: 확인 필요 (그룹 스냅샷까지는 완료)');
    }
    lines.push('7단계 복제본 인스턴스 생성: 안 됨 (위 오류 참고)');
    if (group) {
      const leftover = [`볼륨 그룹 ${group.name} ${group.status}`, ...snapshots.map(item => `볼륨 그룹 스냅샷 ${item.name} ${item.status}`)];
      lines.push(`정리: 안 됨 (남은 임시 자원: ${leftover.join(', ')})`);
    }
  } else {
    const leftover = [
      ...(group ? [`볼륨 그룹 ${group.name} ${group.status}`] : []),
      ...snapshots.map(item => `볼륨 그룹 스냅샷 ${item.name} ${item.status}`),
    ];
    lines.push(`정리: 안 됨 (남은 임시 자원: ${leftover.join(', ') || '없음'})`);
  }
  return ['[복제 단계 점검] 안 된 항목', ...lines.map(line => ` - ${line}`)].join('\n');
}

/** 복제본 확인이 실패하면 남은 임시 자원을 조사해 오류 메시지에 붙인다. */
async function withLeftoverReport<T>(page: Page, testInfo: TestInfo, run: () => Promise<T>): Promise<T> {
  try {
    return await run();
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    let summary = '';
    try {
      const sourceId = await readSourceInstanceId(page, requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME));
      summary = await describeReplicationFailure(page, testInfo, sourceId, 'clone');
    } catch (reportError) {
      summary = `[복제 단계 점검] 임시 자원 조사 실패: ${reportError instanceof Error ? reportError.message.split('\n')[0] : String(reportError)}`;
    }
    console.log(`[INT-CON-024]\n${summary}`);
    detail({ replicationCheck: summary.split('\n').slice(1).join(' / ') || summary });
    throw new Error(`${message}\n${summary}`, { cause: error });
  }
}

/** 복제 요청. 복제본 이름을 ids.env에 저장하고 돌려준다. 복제용 볼륨 그룹 생성 확인까지 4단계. */
export async function requestInstanceClone(page: Page, testInfo: TestInfo, total: number): Promise<string> {
  const sourceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  let sourceId = '';

  await step(1, total, '복제 화면 열기', async () => {
    sourceId = await readSourceInstanceId(page, sourceName);
    detail({ source: sourceName, sourceId, project: TEST_ENV.projectName });
    const row = await findInstanceRow(page, sourceName);
    await expect(row).toContainText(/ACTIVE|활성/i);
    await openRowAction(page, row, /^복제$/);
    await expect(clonePageHeading(page), '인스턴스 복제 화면').toBeVisible({ timeout: 30_000 });
    await expect(cloneSection(page), '복제 인스턴스 영역').toBeVisible({ timeout: 15_000 });
  });

  const cloneName = await step(2, total, '복제 설정 입력', async () => {
    const name = generateResourceName('vm-clone');
    await renameClone(page, name);
    await editCloneField(page, '설명', CLONE_DESCRIPTION);
    await addCloneSegment(page, networkName);
    await selectCloneSecurityGroup(page, securityGroupName);
    const consistent = wantsConsistentSnapshot();
    await setConsistentSnapshot(page, consistent);
    detail({
      name,
      description: CLONE_DESCRIPTION,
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

  await step(4, total, '복제 작업 시작 확인(볼륨 그룹)', async () => {
    await expectReplicationGroupCreated(page, testInfo, sourceId);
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
  const cloneName = await requestInstanceClone(page, testInfo, 6);
  await step(5, 6, '복제본 생성 확인', async () => {
    await withLeftoverReport(page, testInfo, () => waitForCloneActive(page, cloneName, CLONE_WAIT_TIMEOUT_MS, false));
    detail({ clone: cloneName, result: 'ACTIVE' });
    await captureStep(page, testInfo, 'INT-CON-024-clone-active');
  });
  await step(6, 6, '복제 임시 자원 정리 확인', async () => {
    const sourceId = await readSourceInstanceId(page, requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME));
    await expectReplicationGroupCleaned(page, testInfo, sourceId);
  });
}

/** Nova 마지막 확인: 목록에 복제본이 없으면 실패, 있으면 ACTIVE 확인 → 복제용 볼륨 그룹 정리 확인. */
export async function verifyRequestedInstanceClone(page: Page, testInfo: TestInfo): Promise<void> {
  await step(1, 2, '복제본 생성 확인', async () => {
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
    await withLeftoverReport(page, testInfo, () => waitForCloneActive(page, cloneName, CLONE_FINAL_WAIT_TIMEOUT_MS, true));
    detail({ clone: cloneName, result: 'ACTIVE' });
    await captureStep(page, testInfo, 'INT-CON-024-clone-active');
  });
  await step(2, 2, '복제 임시 자원 정리 확인', async () => {
    const sourceId = await readSourceInstanceId(page, requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME));
    await expectReplicationGroupCleaned(page, testInfo, sourceId);
  });
}
