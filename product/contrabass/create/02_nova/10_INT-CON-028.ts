import {
  expect,
  type BrowserContext,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { IDS_KEYS, requireIdsEnv, TEST_ENV } from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import { CONTRABASS_MENU, openContrabassList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import {
  findInstanceRow,
  readInstanceHost,
  readInstanceId,
  waitForInstancePowerMenuReady,
} from '../../support/nova-instance';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
  waitForGuestConsoleShell,
} from '../../support/console';
import { waitForInstancesMigratedByApi } from '../../support/instance-status-api';
import { countEnabledUpComputeHosts } from './nova-ui';

type MigrationType = 'LIVE' | 'COLD';

function requireLiveBlockMigration(): boolean {
  const value = TEST_ENV.blockMigration;
  if (value === 'true') return true;
  if (value === 'false') return false;
  throw new Error(
    `INT-CON-028 Live 블록 마이그레이션 값(BLOCK_MIGRATION=${value})이 true/false가 아닙니다. 런처의 02_nova > 마이그레이션 관련 설정에서 다시 선택하세요.`,
  );
}

async function migrationDialog(page: Page): Promise<Locator> {
  const roleDialog = page.getByRole('dialog', {
    name: /인스턴스 마이그레이션|Instance Migration|Migration/i,
  }).first();
  if (await roleDialog.isVisible().catch(() => false)) return roleDialog;

  const fallback = page.locator('.ant-modal:visible')
    .filter({ hasText: /인스턴스 마이그레이션|Instance Migration|Migration/i })
    .first();
  await expect(fallback).toBeVisible({ timeout: 15_000 });
  return fallback;
}

async function selectMigrationType(
  root: Locator,
  type: MigrationType,
): Promise<void> {
  const name = type === 'LIVE' ? /\bLive\b|라이브/i : /\bCold\b|콜드/i;
  const roleRadio = root.getByRole('radio', { name }).first();
  if (await roleRadio.isVisible().catch(() => false)) {
    await roleRadio.check();
    await expect(roleRadio).toBeChecked();
    return;
  }

  const radio = root.locator(
    `input[type="radio"][value="${type.toLowerCase()}"]`,
  ).first();
  await expect(radio).toBeAttached({ timeout: 15_000 });
  await radio.check({ force: true });
  await expect(radio).toBeChecked();
}

async function enableAutomaticHost(root: Locator): Promise<void> {
  const namedSwitch = root.getByRole('switch', {
    name: /호스트 자동 지정|Automatically select host|Auto select host/i,
  }).first();
  const switchControl = await namedSwitch.isVisible().catch(() => false)
    ? namedSwitch
    : root.locator('.ant-flex')
      .filter({ hasText: /호스트 자동 지정|Automatically select host|Auto select host/i })
      .getByRole('switch')
      .first();

  await expect(switchControl).toBeVisible({ timeout: 15_000 });
  if (await switchControl.getAttribute('aria-checked') !== 'true') {
    await switchControl.click();
  }
  await expect(switchControl).toHaveAttribute('aria-checked', 'true');
}

async function setLiveBlockMigration(root: Locator, enabled: boolean): Promise<void> {
  const roleCheckbox = root.getByRole('checkbox', { name: /블록 마이그레이션|Block Migration/i }).first();
  const checkbox = await roleCheckbox.isVisible().catch(() => false)
    ? roleCheckbox
    : root.locator('.ant-checkbox-wrapper')
      .filter({ hasText: /블록 마이그레이션|Block Migration/i })
      .locator('input[type="checkbox"]')
      .first();
  await expect(checkbox).toBeVisible({ timeout: 15_000 });

  if (enabled) {
    await expect(checkbox).toBeEnabled();
    await checkbox.check({ force: true });
    await expect(checkbox).toBeChecked();
    return;
  }

  if (await checkbox.isEnabled()) {
    await checkbox.uncheck({ force: true });
  }
  await expect(checkbox).not.toBeChecked();
}

async function migrateInstance(
  page: Page,
  instanceName: string,
  previousHost: string,
  type: MigrationType,
  liveBlockMigration: boolean,
): Promise<{ host: string }> {
  const row = await findInstanceRow(page, instanceName);
  const id = await readInstanceId(row, instanceName);
  await openRowAction(page, row, /마이그레이션|Migration/i);
  const modal = await migrationDialog(page);

  await selectMigrationType(modal, type);
  await enableAutomaticHost(modal);

  // 블록 마이그레이션은 Live에서만 환경설정에 맞춘다.
  if (type === 'LIVE') {
    await setLiveBlockMigration(modal, liveBlockMigration);
  }

  const responsePromise = page.waitForResponse(response => (
    ['POST', 'PUT'].includes(response.request().method())
    && /\/compute\/servers\/[^/]+\/[^?]*migrat/i.test(response.url())
    && response.status() !== 401
  ), { timeout: 120_000 });
  const submit = modal.getByRole('button', { name: /확인|마이그레이션|Confirm|Migrate/i }).last();
  await expect(submit).toBeVisible({ timeout: 15_000 });
  await expect(submit).toBeEnabled();
  await submit.click();
  await assertContrabassResponse(
    await responsePromise,
    `${instanceName} ${type} 마이그레이션`,
  );

  const hosts = await waitForInstancesMigratedByApi(page, [{ id, name: instanceName }], TEST_ENV.projectName, {
    sourceHost: previousHost,
    timeout: 10 * 60_000,
  });
  const host = hosts.get(id);
  await openContrabassList(page, CONTRABASS_MENU.instance.pathPrefix, TEST_ENV.projectName);
  const migratedRow = await findTableRow(page, instanceName);
  const uiHost = await readInstanceHost(page, migratedRow);
  expect(uiHost, `${instanceName}의 화면 호스트가 API 결과와 일치해야 합니다.`).toBe(host);
  return { host: uiHost };
}

async function captureUptime(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  evidenceName: string,
  marker: string,
): Promise<void> {
  await waitForInstancePowerMenuReady(page, instanceName);
  const row = await findInstanceRow(page, instanceName);
  const consolePage = await openInstanceWebConsole(page, context, instanceName, row);
  try {
    await loginGuestConsole(
      consolePage,
      TEST_ENV.guestUsername as string,
      TEST_ENV.guestPassword as string,
    );
    await waitForGuestConsoleShell(consolePage);
    await runGuestConsoleCommands(consolePage, [
      `echo "=== ${marker} ==="`,
      'uptime',
      'uptime -s',
    ]);
    await captureStep(consolePage, testInfo, evidenceName);
  } finally {
    await consolePage.close().catch(() => undefined);
    await page.bringToFront().catch(() => undefined);
  }
}

export async function verifyInstanceMigration(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-028 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }
  const liveBlockMigration = requireLiveBlockMigration();
  const instanceName = requireIdsEnv(IDS_KEYS.DHCP_INSTANCE_NAME);

  const initialHost = await step(1, 4, '인스턴스·호스트 상태 확인', async () => {
    const hostCount = await countEnabledUpComputeHosts(page);
    if (hostCount < 2) {
      throw new Error(`INT-CON-028 실행에는 Enabled/Up 컴퓨트 호스트가 2대 이상 필요합니다. 현재 ${hostCount}대입니다.`);
    }

    const initialRow = await findInstanceRow(page, instanceName);
    await expect(initialRow).toContainText(/ACTIVE|활성/i);
    await expect(initialRow).toContainText(/RUNNING|실행|가동/i);
    const host = await readInstanceHost(page, initialRow);
    detail({ instance: instanceName, project: TEST_ENV.projectName, host, hosts: hostCount });
    await captureStep(page, testInfo, 'INT-CON-028-before-live-host');
    await captureUptime(
      page,
      context,
      testInfo,
      instanceName,
      'INT-CON-028-before-live',
      'BEFORE LIVE MIGRATION',
    );
    return host;
  });

  const liveResult = await step(2, 4, 'Live 마이그레이션 확인', async () => {
    const result = await migrateInstance(
      page,
      instanceName,
      initialHost,
      'LIVE',
      liveBlockMigration,
    );
    detail({ route: `${initialHost} > ${result.host}` });
    await captureStep(page, testInfo, 'INT-CON-028-live-completed');
    await captureUptime(
      page,
      context,
      testInfo,
      instanceName,
      'INT-CON-028-after-live-console',
      'AFTER LIVE MIGRATION',
    );
    return result;
  });

  await step(3, 4, 'Cold 마이그레이션 확인', async () => {
    const result = await migrateInstance(
      page,
      instanceName,
      liveResult.host,
      'COLD',
      liveBlockMigration,
    );
    detail({ route: `${liveResult.host} > ${result.host}` });
    await captureStep(page, testInfo, 'INT-CON-028-cold-completed');
    await captureUptime(
      page,
      context,
      testInfo,
      instanceName,
      'INT-CON-028-after-cold-console',
      'AFTER COLD MIGRATION',
    );
  });

  await step(4, 4, '인스턴스 상태 확인', async () => {
    const finalRow = await findInstanceRow(page, instanceName);
    await expect(finalRow).toContainText(/ACTIVE|활성/i);
    await expect(finalRow).toContainText(/RUNNING|실행|가동/i);
    await captureStep(page, testInfo, 'INT-CON-028-success');
  });
}
