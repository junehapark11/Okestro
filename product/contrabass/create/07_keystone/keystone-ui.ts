import { type Locator, type Page } from '@playwright/test';

import { waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { openRowAction } from '../../ui/table';

export { switchContrabassProject } from '../../support/project';

/** 관리 > 프로젝트 목록에서 이름으로 검색해 행을 돌려준다. 없으면 undefined. */
export async function findProjectRow(page: Page, projectName: string): Promise<Locator | undefined> {
  await openContrabassMenuList(page, CONTRABASS_MENU.project);
  await page.getByPlaceholder(/항목 이름|Please enter|입력/).first().fill(projectName);
  await page.keyboard.press('Enter');
  await waitForContrabassListReady(page);
  const row = page.locator('tbody tr').filter({
    has: page.getByText(projectName, { exact: true }),
  }).first();
  return await row.count() > 0 ? row : undefined;
}

/** 프로젝트 행 작업 "쿼터 수정"으로 쿼터 편집 화면을 연다. */
export async function openProjectQuotaEdit(page: Page, projectName: string): Promise<void> {
  const row = await findProjectRow(page, projectName);
  if (!row) throw new Error(`프로젝트 "${projectName}"를 목록에서 찾지 못했습니다.`);
  await openRowAction(page, row, /쿼터 수정|Edit Quota/);
  await page.waitForURL(url => url.pathname.includes('/quota/') && url.pathname.includes('/edit'), {
    timeout: 25_000,
  });
}
