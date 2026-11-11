import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { waitForContrabassListReady } from '../../ui/screen';
import { findTableRow, openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';

/*
 * 최적배치를 조회할 호스트 그룹. 런처(npm test)에서 고르면 PW_HOST_GROUP으로 전달되고,
 * 비어 있으면 호스트 그룹 목록의 첫 번째 항목을 사용한다.
 */
function selectedHostGroup(): string | undefined {
  return process.env.PW_HOST_GROUP?.trim() || undefined;
}

// 화면 문구의 띄어쓰기("최적배치" / "최적 배치") 차이를 허용한다.
const OPTIMAL_PLACEMENT = /^최적\s*배치$/;
const OPTIMAL_PLACEMENT_TITLE = /최적\s*배치/;
const OPTIMAL_PLACEMENT_QUERY = /^최적\s*배치\s*조회$/;

/**
 * INT-CON-049 호스트 그룹 최적배치 조회.
 * 관리 > 호스트 그룹 → 호스트 그룹 행 작업 > 최적배치 → 최적배치 화면(페이지형)
 *   - "호스트" 영역: 그룹 소속 호스트 표
 *   - "최적 배치 제안" 영역: "최적 배치 조회" 버튼, 제안 선택(조회 전 "yyyy.mm.dd hh:mm:ss 기준"), 대상 호스트 상세
 * → 최적 배치 조회 → 결과 화면 캡처. 조회까지만 하고 최적배치 실행(VM 재배치)은 하지 않는다.
 */
export async function captureOptimalPlacement(page: Page, testInfo: TestInfo): Promise<void> {
  await step(1, 3, '호스트 그룹 목록 확인', async () => {
    await openMenuGroup(page, '관리');
    await clickMenuItem(page, '호스트 그룹');
    await waitForContrabassListReady(page);
    await captureStep(page, testInfo, 'INT-CON-049-01-host-groups');
  });

  await step(2, 3, '최적배치 화면 진입', async () => {
    const configured = selectedHostGroup();
    const row = configured
      ? await findTableRow(page, configured)
      : page.locator('tbody tr.ant-table-row').first();
    await expect(row, '호스트 그룹 목록에 항목이 있어야 합니다.').toBeVisible({ timeout: 20_000 });
    const groupName = configured ?? (await row.locator('td').nth(1).innerText().catch(() => '')).trim();
    console.log(`[INT-CON-049] 최적배치 조회 호스트 그룹: ${groupName || '(목록 첫 번째)'}`);

    await openRowAction(page, row, OPTIMAL_PLACEMENT);
    await waitForCreateSurface(page, OPTIMAL_PLACEMENT_TITLE);
    await expect(page.getByText(/최적\s*배치\s*제안/).first()).toBeVisible({ timeout: 20_000 });
    await waitForContrabassListReady(page);
    await captureStep(page, testInfo, 'INT-CON-049-02-optimal-placement');
    detail({ hostGroup: groupName });
  });

  // 페이지형 화면이라 버튼은 화면 전체에서 찾는다.
  await step(3, 3, '최적배치 조회', async () => {
    const queryButton = page.getByRole('button', { name: OPTIMAL_PLACEMENT_QUERY }).filter({ visible: true }).last();
    await expect(queryButton).toBeEnabled({ timeout: 20_000 });
    await queryButton.click();

    /*
     * 조회 버튼은 누른 뒤 사라지는 것이 정상이므로 완료 판단에 쓰지 않는다.
     * 이전 결과가 있으면 "제안 선택"이 사라졌다가 조회가 끝나면 다시 나타나고, 첫 조회면 결과와 함께 나타난다.
     * 제안이 없으면 기준 시각은 "yyyy.mm.dd hh:mm:ss 기준" 자리표시 그대로이므로, 완료 판단에는 쓰지 않고 로그로만 남긴다.
     */
    const startedAt = Date.now();
    const proposalTitle = page.getByText(/^\s*제안 선택/).first();
    await proposalTitle.waitFor({ state: 'hidden', timeout: 10_000 }).catch(() => undefined);
    await expect(proposalTitle, '"제안 선택" 영역이 나타나야 합니다.').toBeVisible({ timeout: 5 * 60_000 });
    await waitForContrabassListReady(page);

    const basisTime = page.getByText(/\d{4}\.\d{2}\.\d{2}\s+\d{2}:\d{2}(:\d{2})?\s*기준/).first();
    const basis = await basisTime.isVisible().catch(() => false)
      ? (await basisTime.innerText()).trim()
      : '제안 없음: 기준 시각 미표시';
    console.log(`[INT-CON-049] 최적배치 조회 완료 (${basis}, ${Math.round((Date.now() - startedAt) / 1000)}초)`);

    // 페이지 안쪽 영역이 따로 스크롤되어 아래쪽이 잘리므로, "제안 선택"을 맨 위로 올려 제안·대상 호스트 상세가 보이게 한 뒤 캡처한다.
    await proposalTitle.evaluate(element => element.scrollIntoView({ block: 'start' }));
    await captureStep(page, testInfo, 'INT-CON-049-03-optimal-placement-result');
    detail({ basis });
  });
}
