import { expect, type Page } from '@playwright/test';

import { waitForContrabassReady } from '../ui/screen';

/** 상단 프로젝트 선택에서 "전체 프로젝트"를 고를 때 쓰는 이름 */
export const ALL_PROJECTS = '전체 프로젝트';

/**
 * 상단 프로젝트 선택(⇄, .btn-navigator)으로 현재 프로젝트를 바꾼다.
 * 팀원이 TC마다 하던 전환을 없애며 지운 switchProject(7a9de56 이전 utils.ts)를 되살린 것.
 * suitePage를 모든 TC가 함께 쓰므로, 바꾼 TC는 끝날 때 반드시 TEST_PROJECT_NAME으로 되돌려야 한다.
 * (INT-CON-046 쿼터 프로젝트, INT-CON-003 전체 프로젝트)
 */
export async function switchContrabassProject(page: Page, projectName: string): Promise<void> {
  const current = page.locator('.btn-navigator .name-sub').first();
  if (
    !new URL(page.url()).pathname.startsWith('/contrabass/')
    || !await current.isVisible().catch(() => false)
  ) {
    await page.goto('/contrabass/dashboard', { waitUntil: 'domcontentloaded' });
  }
  await waitForContrabassReady(page);
  if ((await current.innerText()).trim() === projectName) return;

  await page.locator('.btn-navigator').first().click();
  const popover = page.locator('.ant-popover.navigator-wrap').first();
  await expect(popover).toBeVisible({ timeout: 15_000 });
  // 검색창은 프로젝트 이름용이라 "전체 프로젝트"는 검색하지 않고 바로 고른다.
  if (projectName !== ALL_PROJECTS) {
    await popover.locator('input').first().fill(projectName);
  }
  const projectButton = popover.getByRole('button', { name: projectName, exact: true })
    .or(popover.getByText(projectName, { exact: true }))
    .first();
  await expect(projectButton).toBeVisible({ timeout: 20_000 });
  await projectButton.click();
  await popover.locator('button').filter({ hasText: /확인|Confirm/ }).first().click();
  await expect(popover).toBeHidden({ timeout: 20_000 });
  await waitForContrabassReady(page, projectName === ALL_PROJECTS ? undefined : projectName);
}
