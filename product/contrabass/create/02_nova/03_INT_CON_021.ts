import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  assertContrabassResponse,
  createNovaInstance,
  findInstanceRow,
  loginGuestConsole,
  openInstanceWebConsole,
  openRowAction,
  runGuestConsoleCommands,
  selectTableRow,
  switchProject,
  waitForCreateSurface,
  waitForInstanceStatus,
} from '../../utils';

function formItem(root: Locator, label: RegExp): Locator {
  return root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function enableNonstopResize(page: Page, instanceName: string): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  await openRowAction(page, row, /^수정$|Edit/i);
  const surface = await waitForCreateSurface(page, /인스턴스 수정|Edit Instance/);
  const item = formItem(surface, /무중단 인스턴스 유형 변경 허용/);
  const toggle = surface.getByRole('switch', { name: /무중단 인스턴스 유형 변경 허용/ }).first()
    .or(item.getByRole('switch').first());
  await expect(toggle).toBeVisible({ timeout: 15_000 });
  if (await toggle.getAttribute('aria-checked') !== 'true') await toggle.click();

  for (const placeholder of [/가상 CPU를 입력해 주세요/, /메모리를 입력해 주세요/]) {
    const input = surface
      .getByRole('spinbutton')
      .and(surface.getByPlaceholder(placeholder))
      .and(surface.locator('input:enabled'))
      .first();
    await expect(input).toBeVisible({ timeout: 10_000 });
    await input.fill('16');
    await input.press('Tab');
    await expect(input).toHaveValue('16');
  }
  const responsePromise = page.waitForResponse(
    response => response.request().method() === 'PUT'
      && /\/compute\/servers\/[^/?]+(?:\?|$)/.test(response.url()),
    { timeout: 30_000 },
  );
  const submit = surface.getByRole('button', { name: '수정', exact: true });
  await expect(submit).toBeVisible({ timeout: 15_000 });
  await expect(submit).toBeEnabled();
  await submit.click();
  await assertContrabassResponse(await responsePromise, '무중단 인스턴스 설정');
}

async function resizeNonstopInstance(
  page: Page,
  instanceName: string,
  flavorName: string,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  await openRowAction(page, row, /사양\s*변경|Resize/);
  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const nonstop = modal.getByRole('radio', { name: /무중단 사양 변경/ }).first();
  await expect(nonstop).toBeVisible({ timeout: 15_000 });
  await nonstop.check();
  await expect(nonstop).toBeChecked();
  await expect(modal.getByText(/최소 가상 CPU|최소 가상 메모리|라이브 리사이즈/).first())
    .toBeVisible();

  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력|이름/).first();
  await search.fill(flavorName);
  await search.press('Enter');
  await selectTableRow(modal.locator('tbody tr').filter({ hasText: flavorName }).first());
  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /\/compute\/servers\/[^/]+\/action\/resize(?:\?|$)/.test(response.url())
  ), { timeout: 45_000 });
  await modal.getByRole('button', { name: /무중단 사양 변경|확인|변경/ }).last().click();
  await assertContrabassResponse(await responsePromise, '무중단 인스턴스 사양 변경');
  await waitForInstanceStatus(page, instanceName, /ACTIVE|활성/i, 10 * 60_000);
}

export async function verifyNonstopInstance(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT_CON_021 실행에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const instanceName = generateResourceName('vm-nonstop');
  await switchProject(page, TEST_ENV.projectName);
  await createNovaInstance(page, {
    role: 'NONSTOP',
    name: instanceName,
    idsKey: IDS_KEYS.NONSTOP_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    enableNonstop: false,
  });

  await enableNonstopResize(page, instanceName);
  await waitForInstanceStatus(page, instanceName, /ACTIVE|활성/i, 10 * 60_000);

  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  const commands = [
    'lscpu | grep "^CPU(s):"',
    'free -h',
    'uptime -s',
  ] as const;
  const finalFlavor = requireIdsEnv(IDS_KEYS.MIG_FLAVOR_NAME);
  try {
    await loginGuestConsole(
      consolePage,
      TEST_ENV.guestUsername,
      TEST_ENV.guestPassword,
    );
    await runGuestConsoleCommands(consolePage, [
      'clear',
      'echo "=== BEFORE RESIZE ==="',
      ...commands,
    ]);
    await captureStep(consolePage, testInfo, 'INT_CON_021-before-resize');

    await resizeNonstopInstance(page, instanceName, finalFlavor);
    await runGuestConsoleCommands(consolePage, [
      'clear',
      'echo "=== AFTER RESIZE ==="',
      ...commands,
    ]);
    await captureStep(consolePage, testInfo, 'INT_CON_021-after-resize');
  } finally {
    await consolePage.close().catch(() => undefined);
  }

  const row = await findInstanceRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await expect(row).toContainText(finalFlavor);
  await row.getByRole('link', { name: instanceName, exact: true }).click();
  await expect(page.getByText(finalFlavor, { exact: true }).first()).toBeVisible();
  await expect(page.getByText(/ACTIVE|활성/i).first()).toBeVisible();
  await expect(page.getByText(/RUNNING|실행/i).first()).toBeVisible();
  await captureStep(page, testInfo, 'INT_CON_021-success');
}
