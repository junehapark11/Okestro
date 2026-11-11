import { expect, type BrowserContext, type Locator, type Page, type TestInfo } from '@playwright/test';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import { assertValidCinderResourceName, cinderInstancePrerequisites, newCinderResourceName } from '../../support/cinder-data';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import { clickListRefresh, openContrabassList } from '../../ui/menu';
import { findTableRow, openRowAction } from '../../ui/table';
import {
  clickListCreate,
  pageCreateSurface,
  selectDropdownOption,
  submitCreateForm,
} from '../../ui/form';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';

const VOLUME_SIZE_GIB = '12';

const MOUNT_COMMANDS = [
  'mkdir -p /mnt/mydata',
  'mkfs.ext4 -F /dev/vdb',
  'mount /dev/vdb /mnt/mydata',
  'lsblk',
  'echo "Hello, OpenStack!" | sudo tee /mnt/mydata/hhh.txt',
  'cat /mnt/mydata/hhh.txt',
  'umount /mnt/mydata',
  'lsblk',
] as const;

// 복원 볼륨은 원본 인스턴스에 두 번째로 연결되므로 /dev/vdc로 붙는다.
const RESTORED_VOLUME_COMMANDS = [
  'lsblk',
  'mkdir -p /mnt/mydata',
  'mount /dev/vdc /mnt/mydata',
  'lsblk',
  'ls /mnt/mydata',
  'cat /mnt/mydata/hhh.txt',
  'umount /mnt/mydata',
  'lsblk',
] as const;

type SwiftResourceKey =
  | typeof IDS_KEYS.SWIFT_VOLUME_NAME
  | typeof IDS_KEYS.SWIFT_BACKUP_SCHEDULE_NAME
  | typeof IDS_KEYS.SWIFT_RESTORED_VOLUME_NAME
  | typeof IDS_KEYS.SWIFT_RESTORE_INSTANCE_NAME;

function scheduleClock(now = new Date()): { hour: RegExp; minute: RegExp } {
  const target = new Date(now.getTime() + 2 * 60_000);
  return {
    hour: new RegExp(`^0?${target.getHours()}$`),
    minute: new RegExp(`^0?${target.getMinutes()}$`),
  };
}

async function selectVolumeForBackup(page: Page, volumeName: string): Promise<void> {
  const volumeSection = page.locator('div').filter({ hasText: /볼륨 선택/ }).filter({
    has: page.getByPlaceholder(/항목 이름 또는 값을 입력해 주세요/),
  }).last();
  const search = volumeSection.getByPlaceholder(/항목 이름 또는 값을 입력해 주세요/).first();
  await expect(search).toBeVisible({ timeout: 20_000 });
  await search.fill(volumeName);
  const searchButton = search.locator('xpath=ancestor::*[contains(@class,"ant-input-search")][1]')
    .locator('.ant-input-search-button').first();
  if (await searchButton.isVisible().catch(() => false)) {
    await searchButton.click();
  } else {
    await search.press('Enter');
  }

  const row = volumeSection.locator('tbody tr').filter({ hasText: volumeName }).last();
  await expect(row).toBeVisible({ timeout: 20_000 });

  let radio = row.locator('.ant-radio-wrapper, .ant-radio').first();
  if (await radio.count() === 0) {
    const rowIndex = await row.evaluate(element => {
      const rows = Array.from(element.parentElement?.querySelectorAll(':scope > tr') ?? []);
      return rows.indexOf(element);
    });
    radio = volumeSection.locator('.ant-table-fixed-left tbody tr').nth(rowIndex)
      .locator('.ant-radio-wrapper, .ant-radio').first();
  }
  await expect(radio, `${volumeName} 라디오`).toBeVisible({ timeout: 10_000 });
  await radio.click();
  await expect.poll(async () => {
    const className = `${await radio.getAttribute('class') ?? ''} ${await radio.locator('.ant-radio').first().getAttribute('class').catch(() => '') ?? ''}`;
    return /ant-radio-checked|ant-radio-wrapper-checked/.test(className);
  }, { timeout: 5_000 }).toBe(true);
}

async function selectClockPart(page: Page, unit: '시' | '분', option: RegExp): Promise<void> {
  const timeLabel = page.getByText('시간 선택', { exact: true }).first();
  const unitLabel = timeLabel.locator(`xpath=following::*[normalize-space()="${unit}"][1]`);
  const select = unitLabel.locator('xpath=preceding::div[contains(concat(" ", normalize-space(@class), " "), " ant-select ")][1]');
  await selectDropdownOption(select, option);
}

async function checkEveryDay(page: Page): Promise<void> {
  const label = page.getByText('전체 요일', { exact: true }).first();
  await expect(label).toBeVisible({ timeout: 20_000 });
  await label.scrollIntoViewIfNeeded();
  const toggle = label.locator('xpath=ancestor::label[1]');
  const target = await toggle.count() ? toggle : label;
  await target.click();
  await expect.poll(async () => {
    const className = await target.getAttribute('class') ?? '';
    return /checked/.test(className) || await target.locator('.ant-checkbox-checked').count() > 0;
  }, { timeout: 5_000 }).toBe(true);
}

async function createVolumeBackupSchedule(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  volumeName: string,
): Promise<void> {
  await page.bringToFront();
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, '볼륨 백업 스케줄');
  await clickListCreate(page);

  const scheduleName = await createTrackedSwiftResource(
    IDS_KEYS.SWIFT_BACKUP_SCHEDULE_NAME,
    'bkp-sch',
    async (name) => {
      await page.getByPlaceholder('이름을 입력해 주세요.').first().fill(name);
      await page.getByPlaceholder(/설명을 입력해 주세요/).first().fill('INT-CON-043 볼륨 백업 스케줄');
      await selectVolumeForBackup(page, volumeName);

      const fullBackup = page.getByRole('radio', { name: /풀\s*백업/ }).first();
      await fullBackup.check();
      await expect(fullBackup).toBeChecked();

      const countInput = page.getByText('백업 횟수', { exact: true }).first()
        .locator('xpath=following::input[1]');
      await expect(countInput).toBeVisible({ timeout: 10_000 });
      if (await countInput.inputValue() !== '5') {
        await countInput.fill('5');
      }
      await expect(countInput).toHaveValue('5');

      await checkEveryDay(page);

      const { hour, minute } = scheduleClock();
      await selectClockPart(page, '시', hour);
      await selectClockPart(page, '분', minute);

      const activation = page.getByText('활성화', { exact: true }).first()
        .locator('xpath=following::*[@role="switch" or contains(@class,"ant-switch")][1]');
      if (await activation.isVisible().catch(() => false) && await activation.getAttribute('aria-checked') !== 'true') {
        await activation.click();
      }

      await submitCreateForm(
        page,
        pageCreateSurface(page),
        (url, method) => method === 'POST' && /backup|schedule/i.test(url),
        `${name} 볼륨 백업 스케줄 생성`,
        60_000,
      );
    },
  );

  await expect(await findTableRow(page, scheduleName)).toBeVisible();
  await captureStep(page, testInfo, 'INT-CON-043-backup-schedule');
  await restoreVolumeFromBackup(page, context, testInfo, instanceName, volumeName, scheduleName);
}

const BACKUP_READY = /AVAILABLE|사용\s*가능/i;
const BACKUP_FAILED = /ERROR|FAILED|오류|실패/i;

async function waitForBackupRow(
  page: Page,
  hints: readonly string[],
): Promise<Locator> {
  let found: Locator | undefined;
  let failure = '';
  await expect.poll(async () => {
    for (const hint of hints) {
      const row = page.locator('tbody tr').filter({ hasText: hint }).first();
      if (!await row.isVisible().catch(() => false)) continue;
      const text = (await row.innerText({ timeout: 5_000 }).catch(() => '')).replace(/\s+/g, ' ');
      if (!text) continue;
      if (BACKUP_FAILED.test(text)) {
        failure = text;
        return true;
      }
      if (BACKUP_READY.test(text)) {
        found = row;
        return true;
      }
    }
    await clickListRefresh(page);
    return false;
  }, { timeout: 10 * 60_000, intervals: [1_000, 2_000, 5_000] }).toBe(true);
  if (failure) throw new Error(`볼륨 백업이 실패했습니다: ${failure}`);
  if (!found) throw new Error(`볼륨 백업이 준비되지 않았습니다: ${hints.join(', ')}`);
  return found;
}

async function restoreVolumeFromBackup(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  volumeName: string,
  scheduleName: string,
): Promise<void> {
  console.log('[INT-CON-043] 볼륨 백업 목록에서 준비된 행을 확인합니다');
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, '볼륨 백업');
  const backupRow = await waitForBackupRow(page, [volumeName, scheduleName]);
  console.log('[INT-CON-043] 볼륨 백업 AVAILABLE 확인, 복원 시작');
  await openRowAction(page, backupRow, /복원|Restore/i);

  const volumeTypeName = cinderInstancePrerequisites().volumeTypeName;
  const restoredName = await createTrackedSwiftResource(
    IDS_KEYS.SWIFT_RESTORED_VOLUME_NAME,
    'vol-rst',
    name => submitBackupRestore(page, name, volumeTypeName),
  );

  const ui = new CinderPage(page);
  await waitForRestoredVolumeAvailable(page, restoredName);
  await ui.expectVolumeAvailable(restoredName);
  await captureStep(page, testInfo, 'INT-CON-043-backup-restore');
  await verifyRestoredVolumeOnInstance(page, context, testInfo, instanceName, restoredName);
}

const RESTORE_TIMEOUT_MS = 15 * 60_000;

/**
 * 백업 복원 볼륨이 AVAILABLE이 될 때까지 볼륨 목록 행으로 기다린다.
 * 복원 볼륨은 생성 직후 잠깐 available이었다가 restoring-backup으로 바뀌므로,
 * API의 첫 available만 보고 넘어가면 화면은 RESTORING_BACKUP인 채로 실패한다(2026-11-10 043).
 * 복원 중(RESTORING·CREATING) 표시가 없고 AVAILABLE일 때만 완료로 본다. INT-CON-044도 사용.
 */
export async function waitForRestoredVolumeAvailable(page: Page, volumeName: string): Promise<void> {
  await openContrabassList(page, CINDER_PATHS.volume);
  let lastState = '';
  await expect.poll(async () => {
    await clickListRefresh(page);
    const row = page.locator('tbody tr').filter({ hasText: volumeName }).first();
    if (!await row.isVisible().catch(() => false)) return 'missing';
    const text = (await row.innerText().catch(() => '')).replace(/\s+/g, ' ');
    const state = /ERROR|오류/i.test(text) ? 'error'
      : /RESTORING|CREATING|복원\s*중|생성\s*중/i.test(text) ? 'restoring'
        : /AVAILABLE|사용\s*가능/i.test(text) ? 'available' : 'other';
    if (state !== lastState) console.log(`[Swift] 복원 볼륨 ${volumeName} 상태: ${state} (${text})`);
    lastState = state;
    if (state === 'error') throw new Error(`복원 볼륨 ${volumeName}이(가) 오류 상태입니다: ${text}`);
    return state;
  }, {
    timeout: RESTORE_TIMEOUT_MS,
    intervals: [10_000],
    message: `복원 볼륨 ${volumeName}이(가) ${RESTORE_TIMEOUT_MS / 60_000}분 안에 AVAILABLE이 되지 않았습니다.`,
  }).toBe('available');
}

/** 복원 볼륨을 앞에서 만든 인스턴스에 연결해 웹콘솔에서 데이터를 확인한다. */
async function verifyRestoredVolumeOnInstance(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  restoredVolumeName: string,
): Promise<void> {
  const ui = new CinderPage(page);
  await page.bringToFront();
  await ui.attachVolume(instanceName, restoredVolumeName);

  // 첫 웹콘솔 접속에서 로그인한 세션이 유지되므로 부팅·프롬프트 대기와 재로그인은 하지 않는다.
  const consolePage = await openInstanceWebConsole(page, context, instanceName, undefined, false);
  try {
    await runGuestConsoleCommands(consolePage, RESTORED_VOLUME_COMMANDS, undefined, { fastTyping: true });
    await captureStep(consolePage, testInfo, 'INT-CON-043-restore-mount');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
}

async function submitBackupRestore(
  page: Page,
  restoredName: string,
  volumeTypeName: string,
): Promise<void> {
  const dialog = page.getByRole('dialog').filter({ visible: true }).last();
  const surface = await dialog.isVisible().catch(() => false) ? dialog : page.locator('body');
  const nameInput = surface.getByPlaceholder(/이름을 입력해 주세요/).first();
  await expect(nameInput).toBeVisible({ timeout: 20_000 });
  await nameInput.fill(restoredName);
  await expect(nameInput).toHaveValue(restoredName);

  const description = surface.getByPlaceholder(/설명을 입력해 주세요/).first();
  if (await description.isVisible().catch(() => false)) {
    await description.fill('INT-CON-043 볼륨 백업 복원');
  }

  const typeItem = surface.locator('.ant-form-item').filter({ hasText: /볼륨 타입/ }).first();
  if (await typeItem.isVisible().catch(() => false)) {
    const selector = typeItem.locator('.ant-select').first();
    const selected = (await selector.locator('.ant-select-selection-item').innerText().catch(() => '')).trim();
    if (!selected.includes(volumeTypeName)) {
      await selectDropdownOption(selector, volumeTypeName);
    }
  }

  const sizeInput = surface.locator('.ant-form-item').filter({ hasText: /용량|크기/ }).locator('input').first();
  if (await sizeInput.isVisible().catch(() => false) && await sizeInput.isEnabled().catch(() => false)) {
    if (!(await sizeInput.inputValue()).trim()) {
      await sizeInput.fill(VOLUME_SIZE_GIB);
    }
  }

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'POST'
    && /backup|restore|volume/i.test(response.url())
  ), { timeout: 60_000 });
  const submit = surface.getByRole('button', { name: /^복원$|^확인$|^생성$/ }).last();
  await expect(submit).toBeEnabled();
  const [response] = await Promise.all([responsePromise, submit.click()]);
  await assertContrabassResponse(response, `${restoredName} 볼륨 백업 복원`);
}

async function createTrackedSwiftResource(
  key: SwiftResourceKey,
  resourceType: string,
  create: (name: string) => Promise<void>,
): Promise<string> {
  const name = generateResourceName(resourceType);
  assertValidCinderResourceName(name);
  await create(name);
  saveIdsEnv(key, name);
  return name;
}

export async function mountAdditionalVolumeOnConsole(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-043 웹콘솔 확인에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const data = cinderInstancePrerequisites();
  const ui = new CinderPage(page);

  const instanceName = await step(1, 4, '인스턴스 생성', async () => {
    const name = newCinderResourceName('inst-swift');
    await createReadyInstance(page, IDS_KEYS.SWIFT_INSTANCE_NAME, { ...presetInstanceOptions(), name });
    detail({ name });
    return name;
  });

  const volumeName = await step(2, 4, '추가 볼륨 생성 및 연결', async () => {
    const name = await createTrackedSwiftResource(IDS_KEYS.SWIFT_VOLUME_NAME, 'vol-swift',
      volume => ui.createVolume(data.projectName, {
        name: volume,
        volumeTypeName: data.volumeTypeName,
        sizeGiB: VOLUME_SIZE_GIB,
      }));
    await ui.expectVolumeAvailable(name);
    await ui.attachVolume(instanceName, name);
    detail({ name, sizeGiB: VOLUME_SIZE_GIB, instance: instanceName });
    return name;
  });

  await step(3, 4, '웹콘솔 볼륨 마운트', async () => {
    const consolePage = await openInstanceWebConsole(page, context, instanceName);
    try {
      await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword, {
        waitForPrompts: true,
        promptTimeoutMs: 90_000,
      });
      await runGuestConsoleCommands(consolePage, MOUNT_COMMANDS, undefined, { fastTyping: true });
      await captureStep(consolePage, testInfo, 'INT-CON-043-mount');
    } finally {
      await consolePage.close().catch(() => undefined);
    }
  });

  await step(4, 4, '볼륨 백업 스케줄 생성 및 복원 확인', () => (
    createVolumeBackupSchedule(page, context, testInfo, instanceName, volumeName)
  ));
}
