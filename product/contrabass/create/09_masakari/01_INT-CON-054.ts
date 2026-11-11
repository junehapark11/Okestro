import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { waitForContrabassListReady } from '../../ui/screen';
import { findTableRow } from '../../ui/table';

/*
 * 확인할 HA 설정(Masakari 세그먼트) 이름. 런처(npm test)에서 고르면 PW_MASAKARI_SEGMENT로 전달되고,
 * 비어 있으면 HA 설정 목록의 첫 번째 항목을 사용한다.
 */
function selectedSegmentName(): string | undefined {
  return process.env.PW_MASAKARI_SEGMENT?.trim() || undefined;
}

async function openHaMenu(page: Page, menuName: 'HA 설정' | 'HA 호스트'): Promise<void> {
  await openMenuGroup(page, 'HA 관리');
  await clickMenuItem(page, menuName);
  await waitForContrabassListReady(page);
}

/** HA 설정 목록에서 대상 설정을 열고, 상세의 HA 호스트 탭이 뜰 때까지 기다린다. */
async function openHaSettingDetail(page: Page): Promise<string> {
  const configured = selectedSegmentName();
  const row = configured
    ? await findTableRow(page, configured)
    : page.locator('tbody tr').filter({ has: page.getByRole('link') }).first();
  await expect(row, 'HA 설정 목록에 항목이 있어야 합니다.').toBeVisible({ timeout: 20_000 });

  const nameLink = configured
    ? row.getByText(configured, { exact: true }).first()
    : row.getByRole('link').first();
  const name = (await nameLink.innerText()).trim();
  await nameLink.click();

  const hostTab = page.getByRole('tab', { name: 'HA 호스트', exact: true }).first();
  await expect(hostTab).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText(name, { exact: true }).first()).toBeVisible();
  await waitForContrabassListReady(page);
  return name;
}

/**
 * INT-CON-054 HA(Masakari) 설정 및 HA 호스트 화면 확인.
 * 자원을 생성·변경하지 않고 화면만 캡처한다.
 * HA 관리 > HA 설정 목록 → 선택한 HA 설정 상세(HA 호스트 탭) → HA 관리 > HA 호스트 목록.
 */
export async function captureMasakariScreens(page: Page, testInfo: TestInfo): Promise<void> {
  await step(1, 3, 'HA 설정 목록 확인', async () => {
    await openHaMenu(page, 'HA 설정');
    await captureStep(page, testInfo, 'INT-CON-054-01-ha-settings');
  });

  await step(2, 3, 'HA 설정 상세 확인', async () => {
    const segmentName = await openHaSettingDetail(page);
    console.log(`[INT-CON-054] HA 설정 상세 확인: ${segmentName}`);
    await captureStep(page, testInfo, 'INT-CON-054-02-ha-setting-detail');
    detail({ segment: segmentName });
  });

  await step(3, 3, 'HA 호스트 목록 확인', async () => {
    await openHaMenu(page, 'HA 호스트');
    await captureStep(page, testInfo, 'INT-CON-054-03-ha-hosts');
  });
}
