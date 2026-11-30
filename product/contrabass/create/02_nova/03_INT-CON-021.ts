import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { assertContrabassResponse, waitForContrabassListReady } from '../../ui/screen';
import { findTableRow, openRowAction } from '../../ui/table';
import { waitForCreateSurface } from '../../ui/form';
import {
  waitForInstanceStatus,
} from '../../support/nova-instance';
import { withContrabassAuthRetry } from '../../support/session-retry';
import {
  openPreparedGuestConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';

const NONSTOP_INSTANCE_DESCRIPTION = 'BQA Test Nonstop Resize Instance';
const NONSTOP_MAX_VALUE = '16';
const NONSTOP_OPTION_ATTEMPTS = 5;
const NONSTOP_OPTION_WAIT_MS = 10_000;
const NONSTOP_OPTION_RETRY_MS = 20_000;

function formItem(root: Locator, label: RegExp): Locator {
  return root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function enableNonstopResize(
  page: Page,
  row: Locator,
  instanceName: string,
  descriptionText: string,
): Promise<Locator> {
  await openRowAction(page, row, /^수정$|Edit/i);
  const surface = await waitForCreateSurface(page, /인스턴스 수정|Edit Instance/);
  const description = surface.getByPlaceholder(/설명/).first();
  await expect(description).toBeVisible({ timeout: 15_000 });
  await description.fill(descriptionText);
  await expect(description).toHaveValue(descriptionText);

  const item = formItem(surface, /무중단 인스턴스 유형 변경 허용/);
  const toggle = surface.getByRole('switch', { name: /무중단 인스턴스 유형 변경 허용/ }).first()
    .or(item.getByRole('switch').first());
  await expect(toggle).toBeVisible({ timeout: 15_000 });
  if (await toggle.getAttribute('aria-checked') !== 'true') await toggle.click();
  await expect(toggle).toHaveAttribute('aria-checked', 'true');

  // 최소 값 칸은 읽기 전용이므로 "최대" 제목 바로 뒤의 입력 칸을 정확히 고른다.
  for (const label of [/^최대 가상 CPU/, /^최대 메모리/]) {
    const input = surface.getByText(label).first()
      .locator('xpath=following::input[not(@disabled)][1]');
    await expect(input, `${label} 입력 칸`).toBeVisible({ timeout: 10_000 });
    await input.fill(NONSTOP_MAX_VALUE);
    await input.press('Tab');
    await expect(input).toHaveValue(NONSTOP_MAX_VALUE);
  }
  await withContrabassAuthRetry(page, async () => {
    const responsePromise = page.waitForResponse(
      response => response.request().method() === 'PUT'
        && /\/compute\/servers\/[^/?]+(?:\?|$)/.test(response.url()),
      { timeout: 30_000 },
    );
    const submit = surface.getByRole('button', { name: '수정', exact: true });
    await expect(submit).toBeVisible({ timeout: 15_000 });
    await expect(submit).toBeEnabled();
    await submit.click();
    const response = await responsePromise;
    let maxResources: { maxCpu?: string | number; maxMemory?: string | number; hostName?: string } | undefined;
    try {
      maxResources = response.request().postDataJSON()?.maxResources;
    } catch {
      // 로그에 필요한 요청 본문을 읽지 못해도 응답 검증은 진행한다.
    }
    detail({
      instance: instanceName,
      maxCpu: maxResources?.maxCpu,
      maxMemoryMiB: maxResources?.maxMemory,
      host: maxResources?.hostName,
    });
    await assertContrabassResponse(response, '무중단 인스턴스 설정');
  });
  await waitForInstanceStatus(page, instanceName, /ACTIVE|활성/i, 10 * 60_000);
  return findTableRow(page, instanceName);
}

/**
 * 무중단 사양 변경 항목은 화면을 새로고침해야 나타난다(사용자 확인).
 * 항목이 없으면 창을 닫고 기다렸다가 새로고침 후 다시 연다.
 */
async function openNonstopResizeModal(
  page: Page,
  instanceName: string,
): Promise<{ modal: Locator; nonstop: Locator }> {
  for (let attempt = 1; ; attempt += 1) {
    await page.reload({ waitUntil: 'domcontentloaded' });
    await waitForContrabassListReady(page);
    const row = await findTableRow(page, instanceName);
    await openRowAction(page, row, /사양\s*변경|Resize/);
    const roleDialog = page.getByRole('dialog').last();
    const modal = await roleDialog.isVisible().catch(() => false)
      ? roleDialog
      : page.locator('.ant-modal:visible').last();
    await expect(modal).toBeVisible({ timeout: 15_000 });
    const nonstop = modal.getByRole('radio', { name: /무중단 사양 변경/ }).first();
    const appeared = await nonstop.waitFor({ state: 'visible', timeout: NONSTOP_OPTION_WAIT_MS })
      .then(() => true)
      .catch(() => false);
    if (appeared) return { modal, nonstop };
    if (attempt >= NONSTOP_OPTION_ATTEMPTS) {
      throw new Error('무중단 설정 후 약 2분이 지나도 무중단 사양 변경 항목이 나타나지 않았습니다.');
    }
    console.log(` >> 무중단 사양 변경 항목이 아직 없어 다시 확인합니다 (${attempt + 1}/${NONSTOP_OPTION_ATTEMPTS})`);
    await modal.getByRole('button', { name: /취소|Cancel/ }).last().click();
    await expect(modal).toBeHidden({ timeout: 15_000 });
    await page.waitForTimeout(NONSTOP_OPTION_RETRY_MS);
  }
}

/** 목록이 자동으로 갱신되지 않을 수 있어 새로고침하며 사양 변경 완료를 기다리고 행이 바뀌면 로그를 남긴다. */
async function waitForNonstopFlavor(
  page: Page,
  instanceName: string,
  flavorName: string,
): Promise<Locator> {
  let lastText = '';
  let errorText = '';
  await expect.poll(async () => {
    await page.reload({ waitUntil: 'domcontentloaded' });
    await waitForContrabassListReady(page);
    const row = await findTableRow(page, instanceName).catch(() => undefined);
    if (!row) return false;
    const text = (await row.innerText()).replace(/\s+/g, ' ');
    if (text !== lastText) {
      console.log(` >> 사양 변경 대기: ${text}`);
      lastText = text;
    }
    if (/ERROR|FAILED|오류|실패/i.test(text)) {
      errorText = text;
      return true;
    }
    return /ACTIVE|활성/i.test(text) && text.includes(flavorName);
  }, {
    timeout: 10 * 60_000,
    intervals: [20_000],
    message: `${instanceName}의 인스턴스 유형이 ${flavorName}(으)로 변경되지 않았습니다. 마지막: ${lastText}`,
  }).toBe(true);
  if (errorText) throw new Error(`${instanceName} 사양 변경 중 오류 상태입니다: ${errorText}`);
  return findTableRow(page, instanceName);
}

async function resizeNonstopInstance(
  page: Page,
  row: Locator,
  instanceName: string,
  flavorName: string,
  testInfo: TestInfo,
): Promise<Locator> {
  await page.bringToFront();
  await expect(row).toBeVisible({ timeout: 20_000 });
  await row.scrollIntoViewIfNeeded();
  const { modal, nonstop } = await openNonstopResizeModal(page, instanceName);
  await expect(nonstop).toBeVisible({ timeout: 15_000 });
  await nonstop.scrollIntoViewIfNeeded();
  await nonstop.hover();
  await page.waitForTimeout(700);
  await nonstop.check();
  await expect(nonstop).toBeChecked();
  await expect(modal.getByText(/최소 가상 CPU|최소 가상 메모리|라이브 리사이즈/).first())
    .toBeVisible();

  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력|이름/).first();
  await search.fill(flavorName);
  await search.press('Enter');
  const flavorRow = modal.locator('tbody tr').filter({ hasText: flavorName }).first();
  await expect(flavorRow).toBeVisible({ timeout: 20_000 });
  await flavorRow.scrollIntoViewIfNeeded();
  await flavorRow.hover();
  await page.waitForTimeout(700);
  const flavorRadio = flavorRow.getByRole('radio').first();
  await expect(flavorRadio).toBeVisible({ timeout: 10_000 });
  await flavorRadio.check();
  await expect(flavorRadio).toBeChecked();
  await captureStep(page, testInfo, 'INT-CON-021-resize-selected');
  await page.waitForTimeout(2_000);
  await withContrabassAuthRetry(page, async () => {
    const responsePromise = page.waitForResponse(response => (
      response.request().method() === 'POST'
      && /\/compute\/servers\/[^/]+\/action\/resize(?:\?|$)/.test(response.url())
    ), { timeout: 45_000 });
    const submit = modal.getByRole('button', { name: /무중단 사양 변경|확인|변경/ }).last();
    await expect(submit).toBeVisible({ timeout: 15_000 });
    await expect(submit).toBeEnabled();
    await submit.scrollIntoViewIfNeeded();
    await submit.hover();
    await page.waitForTimeout(1_000);
    await submit.click();
    await assertContrabassResponse(await responsePromise, '무중단 인스턴스 사양 변경');
  });
  const resizedRow = await waitForNonstopFlavor(page, instanceName, flavorName);
  await captureStep(page, testInfo, 'INT-CON-021-resize-completed');
  await page.waitForTimeout(2_000);
  return resizedRow;
}

export async function verifyNonstopInstance(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const { guestUsername, guestPassword } = TEST_ENV;
  if (!guestUsername || !guestPassword) {
    throw new Error('INT-CON-021 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const instanceName = generateResourceName('vm-nonstop');
  const created = await step(1, 7, '인스턴스 생성', async () => {
    await createReadyInstance(page, IDS_KEYS.NONSTOP_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name: instanceName,
      description: NONSTOP_INSTANCE_DESCRIPTION,
      enableNonstop: false,
    });
    detail({ name: instanceName });
    return findTableRow(page, instanceName);
  });
  let row = await step(2, 7, '무중단 사양 변경 설정', () => enableNonstopResize(
    page,
    created,
    instanceName,
    NONSTOP_INSTANCE_DESCRIPTION,
  ));

  const commands = [
    'lscpu | grep "^CPU(s):"',
    'free -h',
    'uptime -s',
  ] as const;
  const finalFlavor = requireIdsEnv(IDS_KEYS.NONSTOP_FLAVOR_NAME);

  const consolePage = await step(3, 7, '인스턴스 웹콘솔 진입', async () => {
    detail({ instance: instanceName });
    return openPreparedGuestConsole(
      page,
      context,
      instanceName,
      row,
      guestUsername,
      guestPassword,
    );
  });
  try {
    await step(4, 7, '변경 전 사양 확인', async () => {
      await runGuestConsoleCommands(consolePage, [
        'echo "=== BEFORE RESIZE ==="',
        ...commands,
      ]);
      await captureStep(consolePage, testInfo, 'INT-CON-021-before-resize');
    });

    row = await step(5, 7, '무중단 사양 변경', async () => {
      await page.bringToFront();
      await page.waitForTimeout(2_000);
      detail({ flavor: finalFlavor });
      return resizeNonstopInstance(
        page,
        row,
        instanceName,
        finalFlavor,
        testInfo,
      );
    });

    await step(6, 7, '변경 후 사양 확인', async () => {
      await consolePage.bringToFront();
      await consolePage.waitForTimeout(1_000);
      await runGuestConsoleCommands(consolePage, [
        'echo "=== AFTER RESIZE ==="',
        ...commands,
      ]);
      await captureStep(consolePage, testInfo, 'INT-CON-021-after-resize');
    });
  } finally {
    await consolePage.close().catch(() => undefined);
  }

  await step(7, 7, '인스턴스 상태 확인', async () => {
    await expect(row).toContainText(/ACTIVE|활성/i);
    await expect(row.getByText(finalFlavor, { exact: false }).first()).toBeVisible();
    await row.getByRole('link', { name: instanceName, exact: true }).click();
    // 상세 화면 세부 정보가 비어 있는 채로 남는 경우가 있음(2026-11-30, 새로고침하면 보임) → 안 보이면 새로고침 후 재확인(최대 3회).
    const flavorText = page.getByText(finalFlavor, { exact: true }).first();
    for (let attempt = 1; ; attempt += 1) {
      const visible = await flavorText.waitFor({ state: 'visible', timeout: 15_000 })
        .then(() => true, () => false);
      if (visible || attempt > 3) break;
      console.log(`INT-CON-021 | 상세 화면 세부 정보가 비어 있어 새로고침합니다 (${attempt}/3).`);
      await page.reload();
    }
    await expect(flavorText).toBeVisible();
    await expect(page.getByText(/ACTIVE|활성/i).first()).toBeVisible();
    await expect(page.getByText(/RUNNING|실행/i).first()).toBeVisible();
    await captureStep(page, testInfo, 'INT-CON-021-success');
  });
}
