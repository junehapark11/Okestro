import { expect, type BrowserContext, type Locator, type Page, type TestInfo } from '@playwright/test';
import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { CinderPage } from '../../support/cinder';
import { assertValidCinderResourceName, cinderInstancePrerequisites } from '../../support/cinder-data';
import {
  generateResourceName,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  assertContrabassResponse,
  clickListCreate,
  clickListRefresh,
  findTableRow,
  loginGuestConsole,
  openInstanceWebConsole,
  openRowAction,
  pageCreateSurface,
  runGuestConsoleCommands,
  selectDropdownOption,
  submitCreateForm,
  switchProject,
  waitForCreateSurface,
} from '../../utils';

const VOLUME_SIZE_GIB = '10';

const MOUNT_COMMANDS = [
  'lsblk',
  'mkdir /mnt/mydata',
  'mkfs.ext4 -F /dev/vdb',
  'mount /dev/vdb /mnt/mydata',
  'echo "Hello, Con" | sudo tee /mnt/mydata/con.txt',
] as const;

// 1차(풀) 백업 이후 추가하는 데이터. 2차(증분) 백업에만 포함된다.
const INCREMENTAL_DATA_COMMANDS = [
  'echo "Hello, Con02" | sudo tee /mnt/mydata/con2.txt',
  'sync',
  'ls /mnt/mydata',
] as const;

// 증분 백업으로 복원한 볼륨(vdc)에 1차·2차 데이터가 모두 있어야 한다.
const RESTORED_VOLUME_COMMANDS = [
  'lsblk',
  'mkdir /mnt/mydata2',
  'mount /dev/vdc /mnt/mydata2',
  'ls /mnt/mydata2',
  'cat /mnt/mydata2/con.txt',
  'cat /mnt/mydata2/con2.txt',
] as const;

type IncrementalResourceKey =
  | typeof IDS_KEYS.SWIFT_INCR_INSTANCE_NAME
  | typeof IDS_KEYS.SWIFT_INCR_VOLUME_NAME
  | typeof IDS_KEYS.SWIFT_INCR_BACKUP_SCHEDULE_NAME
  | typeof IDS_KEYS.SWIFT_INCR_RESTORED_VOLUME_NAME;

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

async function selectClockPart(scope: Page | Locator, unit: '시' | '분', option: RegExp): Promise<void> {
  const timeLabel = scope.getByText('시간 선택', { exact: true }).first();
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

async function createIncrementalBackupSchedule(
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

  const scheduleName = await createTrackedResource(
    IDS_KEYS.SWIFT_INCR_BACKUP_SCHEDULE_NAME,
    'bkp-incr',
    async (name) => {
      await page.getByPlaceholder('이름을 입력해 주세요.').first().fill(name);
      await page.getByPlaceholder(/설명을 입력해 주세요/).first().fill('INT-CON-044 증분 볼륨 백업 스케줄');
      await selectVolumeForBackup(page, volumeName);

      const incrementalBackup = page.getByRole('radio', { name: /증분\s*백업/ }).first();
      await incrementalBackup.check();
      await expect(incrementalBackup).toBeChecked();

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
        `${name} 증분 볼륨 백업 스케줄 생성`,
        60_000,
      );
    },
  );

  await expect(await findTableRow(page, scheduleName)).toBeVisible();
  await captureStep(page, testInfo, 'INT-CON-044-backup-schedule');

  // 1차: 스케줄 첫 실행은 이전 백업이 없으므로 풀 백업이 된다.
  const firstBackup = await waitForNewBackup(page, volumeName, scheduleName, new Set(), '1차(풀)', /풀\s*백업/);
  await captureStep(page, testInfo, 'INT-CON-044-first-backup');

  await writeIncrementalData(page, context, testInfo, instanceName);

  // 2차: 스케줄 시각을 다시 2분 뒤로 바꿔 증분 백업을 한 번 더 받는다.
  await rescheduleBackup(page, scheduleName);
  const secondBackup = await waitForNewBackup(
    page, volumeName, scheduleName, new Set([firstBackup.name]), '2차(증분)', /증분\s*백업/,
  );
  await captureStep(page, testInfo, 'INT-CON-044-incremental-backup');

  await restoreVolumeOntoInstance(page, context, testInfo, instanceName, secondBackup.row);
}

const BACKUP_READY = /AVAILABLE|사용\s*가능/i;
const BACKUP_FAILED = /ERROR|FAILED|오류|실패/i;
const BACKUP_SCHEDULE_WAIT_MS = 150_000;

/*
 * 스케줄 백업 이름은 "{스케줄 이름}-YYYYMMDD-HHmmss" 형식의 일반 텍스트다.
 * 행 안의 링크는 원본 볼륨이므로 이름 패턴으로 백업을 구분한다.
 */
function backupNameFromRow(text: string, scheduleName: string): string {
  const escaped = scheduleName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return text.match(new RegExp(`${escaped}-\\d{8}-\\d{6}`))?.[0] ?? '';
}

/**
 * 스케줄 실행 시각까지 기다린 뒤, knownNames에 없는 새 백업이 AVAILABLE이 될 때까지 기다린다.
 * backupType을 주면 행의 유형(풀 백업/증분 백업)도 확인한다.
 */
async function waitForNewBackup(
  page: Page,
  volumeName: string,
  scheduleName: string,
  knownNames: ReadonlySet<string>,
  label: string,
  backupType?: RegExp,
): Promise<{ row: Locator; name: string }> {
  console.log(`[INT-CON-044] ${label} 볼륨 백업 생성 대기 2분 30초`);
  await page.waitForTimeout(BACKUP_SCHEDULE_WAIT_MS);
  console.log(`[INT-CON-044] ${label} 볼륨 백업 상태 확인 시작`);
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, '볼륨 백업');

  const deadline = Date.now() + 10 * 60_000;
  for (let attempt = 1; Date.now() < deadline; attempt += 1) {
    let lastStatus = '새 백업 행 없음';
    const rows = page.locator('tbody tr').filter({ hasText: volumeName });
    const count = await rows.count();
    for (let index = 0; index < count; index += 1) {
      const row = rows.nth(index);
      // 새로고침 중 행이 사라지면 innerText가 다시 나타날 때까지 기다리므로 짧게 끊는다.
      const text = (await row.innerText({ timeout: 5_000 }).catch(() => '')).replace(/\s+/g, ' ');
      const name = backupNameFromRow(text, scheduleName);
      if (!name || knownNames.has(name)) continue;
      if (BACKUP_FAILED.test(text)) {
        throw new Error(`${label} 볼륨 백업이 실패했습니다: ${text}`);
      }
      if (BACKUP_READY.test(text)) {
        if (backupType && !backupType.test(text)) {
          throw new Error(`${label} 볼륨 백업 유형이 예상과 다릅니다: ${text}`);
        }
        console.log(`[INT-CON-044] ${label} 볼륨 백업 AVAILABLE 확인: ${name}`);
        return { row, name };
      }
      lastStatus = text;
    }
    console.log(`[INT-CON-044] ${label} 볼륨 백업 상태 확인 ${attempt}회차: ${lastStatus.slice(0, 120)}`);
    await clickListRefresh(page);
    await page.waitForTimeout(10_000);
  }
  throw new Error(`${label} 볼륨 백업이 준비되지 않았습니다: ${volumeName}, ${scheduleName}`);
}

/** 1차 백업 이후 원본 볼륨(/mnt/mydata)에 증분 데이터(con2.txt)를 추가한다. */
async function writeIncrementalData(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
): Promise<void> {
  const consolePage = await openInstanceWebConsole(page, context, instanceName, undefined, false);
  try {
    // 첫 웹콘솔 접속에서 로그인한 세션이 유지되므로 다시 로그인하지 않는다.
    await runGuestConsoleCommands(consolePage, INCREMENTAL_DATA_COMMANDS, undefined, { fastTyping: true });
    await captureStep(consolePage, testInfo, 'INT-CON-044-incremental-data');
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

/**
 * 볼륨 백업 스케줄의 실행 시각을 현재 기준 2분 뒤로 수정한다.
 * 행 작업(…) → 수정 → "볼륨 백업 스케줄 수정" 모달 → 시간 선택(시/분) → 수정.
 */
async function rescheduleBackup(page: Page, scheduleName: string): Promise<void> {
  await openMenuGroup(page, '스토리지');
  await clickMenuItem(page, '볼륨 백업 스케줄');
  const row = await findTableRow(page, scheduleName);
  await openRowAction(page, row, /^수정$/);

  const modal = await waitForCreateSurface(page, '볼륨 백업 스케줄 수정');
  await expect(modal.getByPlaceholder('이름을 입력해 주세요.').first()).toHaveValue(scheduleName);

  const { hour, minute } = scheduleClock();
  await selectClockPart(modal, '시', hour);
  await selectClockPart(modal, '분', minute);

  const responsePromise = page.waitForResponse(response => (
    /PUT|PATCH|POST/.test(response.request().method())
    && /backup|schedule/i.test(response.url())
  ), { timeout: 60_000 });
  const submit = modal.getByRole('button', { name: '수정', exact: true }).last();
  await expect(submit).toBeEnabled();
  const [response] = await Promise.all([responsePromise, submit.click()]);
  await assertContrabassResponse(response, `${scheduleName} 볼륨 백업 스케줄 시각 수정`);
  await expect(modal).toBeHidden({ timeout: 30_000 });
  console.log(`[INT-CON-044] ${scheduleName} 스케줄 실행 시각을 2분 뒤로 수정`);
}

async function restoreVolumeOntoInstance(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  backupRow: Locator,
): Promise<void> {
  await openRowAction(page, backupRow, /복원|Restore/i);

  const volumeTypeName = cinderInstancePrerequisites().volumeTypeName;
  const restoredName = await createTrackedResource(
    IDS_KEYS.SWIFT_INCR_RESTORED_VOLUME_NAME,
    'vol-irst',
    name => submitBackupRestore(page, name, volumeTypeName),
  );

  const ui = new CinderPage(page);
  await ui.expectVolumeAvailable(restoredName);
  await captureStep(page, testInfo, 'INT-CON-044-backup-restore');
  await ui.attachVolume(instanceName, restoredName);

  const consolePage = await openInstanceWebConsole(page, context, instanceName, undefined, false);
  try {
    // 첫 웹콘솔 접속에서 로그인한 세션이 유지되므로 다시 로그인하지 않는다.
    await runGuestConsoleCommands(consolePage, RESTORED_VOLUME_COMMANDS, undefined, { fastTyping: true });
    await captureStep(consolePage, testInfo, 'INT-CON-044-restore-mount');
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
    await description.fill('INT-CON-044 증분 볼륨 백업 복원');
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
  await assertContrabassResponse(response, `${restoredName} 증분 볼륨 백업 복원`);
}

async function createTrackedResource(
  key: IncrementalResourceKey,
  resourceType: string,
  create: (name: string) => Promise<void>,
): Promise<string> {
  const name = generateResourceName(resourceType);
  assertValidCinderResourceName(name);
  await create(name);
  saveIdsEnv(key, name);
  return name;
}

export async function createIncrementalVolumeBackup(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-044 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const data = cinderInstancePrerequisites();
  const ui = new CinderPage(page);
  await switchProject(page, data.projectName);
  await ui.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const instanceName = await createTrackedResource(IDS_KEYS.SWIFT_INCR_INSTANCE_NAME, 'inst-incr',
    name => ui.createInstance({
      name,
      imageName: data.imageName,
      flavorName: data.flavorName,
      networkName: data.networkName,
      bootVolumeSizeGiB: VOLUME_SIZE_GIB,
    }));
  await ui.expectInstanceRunning(instanceName);

  const volumeName = await createTrackedResource(IDS_KEYS.SWIFT_INCR_VOLUME_NAME, 'vol-incr',
    name => ui.createVolume(data.projectName, {
      name,
      volumeTypeName: data.volumeTypeName,
      sizeGiB: VOLUME_SIZE_GIB,
    }));
  await ui.expectVolumeAvailable(volumeName);
  await ui.attachVolume(instanceName, volumeName);

  console.log(`[INT-CON-044] ${instanceName} 웹콘솔 진입 전 게스트 부팅 대기 90초`);
  await page.waitForTimeout(90_000);
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword);
    await runGuestConsoleCommands(consolePage, MOUNT_COMMANDS, undefined, { fastTyping: true });
    await captureStep(consolePage, testInfo, 'INT-CON-044-mount');
  } finally {
    await consolePage.close().catch(() => undefined);
  }

  await createIncrementalBackupSchedule(page, context, testInfo, instanceName, volumeName);
}
