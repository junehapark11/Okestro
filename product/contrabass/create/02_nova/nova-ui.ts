import { expect, type Locator, type Page } from '@playwright/test';
import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { TEST_ENV } from '../../support/env';
import {
  createNovaInstance,
  type NovaInstanceCreateOptions,
} from '../../support/nova-instance';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { waitForContrabassListReady } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { findTableRow } from '../../ui/table';

/**
 * 인스턴스 생성 요청과 ACTIVE / RUNNING 확인을 별도 단계로 기록한다.
 */
export async function createNovaInstanceSteps(
  page: Page,
  options: NovaInstanceCreateOptions,
  steps: { form: number; active: number; total: number; label?: string },
): Promise<Locator> {
  const label = steps.label ?? '인스턴스';
  await step(steps.form, steps.total, `${label} 생성 폼 입력`, async () => {
    await createNovaInstance(page, { ...options, skipStatusWait: true });
    resource('CREATED', 'instance', options.name);
    detail({
      name: options.name,
      project: options.projectName ?? TEST_ENV.projectName,
      flavor: options.flavorName,
      network: options.networkName,
      subnet: options.subnetName,
      ip: options.fixedIp,
      keypair: options.toggleKeypairName,
      snapshot: options.instanceSnapshotName,
      host: options.hostName,
    });
  });
  return step(steps.active, steps.total, `${label} 상태 확인`, async () => {
    await waitForInstancesReadyByApi(page, [options.name], options.projectName ?? TEST_ENV.projectName);
    return findTableRow(page, options.name);
  });
}

/** 볼륨 스냅샷 목록에서 접두사가 일치하는 자원의 실제 이름과 행을 찾는다. */
export async function findVolumeSnapshotByPrefix(
  page: Page,
  namePrefix: string,
): Promise<{ name: string; row: Locator }> {
  await openContrabassMenuList(page, CONTRABASS_MENU.volumeSnapshot);

  const row = await findTableRow(page, namePrefix);
  const nameLink = row.getByRole('link').first();
  const name = (
    await nameLink.isVisible().catch(() => false)
      ? await nameLink.innerText()
      : await row.locator('td').nth(1).innerText()
  ).trim();
  if (!name.startsWith(namePrefix)) {
    throw new Error(`볼륨 스냅샷 이름을 확인하지 못했습니다: ${name}`);
  }
  return { name, row };
}

/** 관리 화면에서 Enabled 및 Up 상태인 컴퓨트 호스트 수를 센다. */
export async function countEnabledUpComputeHosts(page: Page): Promise<number> {
  await openContrabassMenuList(page, CONTRABASS_MENU.host);
  const computeTab = page.getByRole('tab', { name: /^컴퓨트$|^Compute$/ }).first();
  await expect(computeTab).toBeVisible({ timeout: 15_000 });
  await computeTab.click();
  await waitForContrabassListReady(page);

  let total = 0;
  for (let pageIndex = 0; pageIndex < 20; pageIndex += 1) {
    const rows = page.locator('tbody tr');
    const count = await rows.count();
    for (let index = 0; index < count; index += 1) {
      const text = (await rows.nth(index).innerText()).replace(/\s+/g, ' ').trim();
      if (!text || /데이터 없음|no data/i.test(text)) continue;
      if (/disabled/i.test(text) || /\bdown\b/i.test(text)) continue;
      if (/\benabled\b/i.test(text) && /\bup\b/i.test(text)) total += 1;
    }

    const next = page.locator('.ant-pagination-next:not(.ant-pagination-disabled)').first();
    if (!(await next.isVisible().catch(() => false))) break;
    await next.click();
    await waitForContrabassListReady(page);
  }
  return total;
}
