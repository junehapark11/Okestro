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
} from '../../utils';

const VOLUME_SIZE_GIB = '10';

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
  | typeof IDS_KEYS.SWIFT_INSTANCE_NAME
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
  const deadline = Date.now() + 10 * 60_000;
  for (let attempt = 1; Date.now() < deadline; attempt += 1) {
    let lastStatus = '행 없음';
    for (const hint of hints) {
      const row = page.locator('tbody tr').filter({ hasText: hint }).first();
      if (!await row.isVisible().catch(() => false)) continue;
      // 새로고침 중 행이 사라지면 innerText가 다시 나타날 때까지 기다리므로 짧게 끊는다.
      const text = (await row.innerText({ timeout: 5_000 }).catch(() => '')).replace(/\s+/g, ' ');
      if (!text) continue;
      if (BACKUP_FAILED.test(text)) {
        throw new Error(`볼륨 백업이 실패했습니다: ${text}`);
      }
      if (BACKUP_READY.test(text)) return row;
      lastStatus = text;
    }
    console.log(`[INT-CON-043] 볼륨 백업 상태 확인 ${attempt}회차: ${lastStatus.slice(0, 120)}`);
    await clickListRefresh(page);
    await page.waitForTimeout(10_000);
  }
  throw new Error(`볼륨 백업이 준비되지 않았습니다: ${hints.join(', ')}`);
}

async function restoreVolumeFromBackup(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  volumeName: string,
  scheduleName: string,
): Promise<void> {
  console.log('[INT-CON-043] 볼륨 백업 생성 대기 2분 30초');
  await page.waitForTimeout(150_000);
  console.log('[INT-CON-043] 볼륨 백업 목록에서 백업 상태 확인 시작');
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
  await ui.expectVolumeAvailable(restoredName);
  await captureStep(page, testInfo, 'INT-CON-043-backup-restore');
  await verifyRestoredVolumeOnInstance(page, context, testInfo, instanceName, restoredName);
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
    throw new Error('INT-CON-043 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }

  const data = cinderInstancePrerequisites();
  const ui = new CinderPage(page);
  await switchProject(page, data.projectName);
  await ui.expectPrerequisiteImageAvailable(data.projectName, data.imageName);

  const instanceName = await createTrackedSwiftResource(IDS_KEYS.SWIFT_INSTANCE_NAME, 'inst-swift',
    name => ui.createInstance({
      name,
      imageName: data.imageName,
      flavorName: data.flavorName,
      networkName: data.networkName,
      bootVolumeSizeGiB: VOLUME_SIZE_GIB,
    }));
  await ui.expectInstanceRunning(instanceName);

  const volumeName = await createTrackedSwiftResource(IDS_KEYS.SWIFT_VOLUME_NAME, 'vol-swift',
    name => ui.createVolume(data.projectName, {
      name,
      volumeTypeName: data.volumeTypeName,
      sizeGiB: VOLUME_SIZE_GIB,
    }));
  await ui.expectVolumeAvailable(volumeName);
  await ui.attachVolume(instanceName, volumeName);

  console.log(`[INT-CON-043] ${instanceName} 웹콘솔 진입 전 게스트 부팅 대기 90초`);
  await page.waitForTimeout(90_000);
  const consolePage = await openInstanceWebConsole(page, context, instanceName);
  try {
    await loginGuestConsole(consolePage, TEST_ENV.guestUsername, TEST_ENV.guestPassword);
    await runGuestConsoleCommands(consolePage, MOUNT_COMMANDS, undefined, { fastTyping: true });
    await captureStep(consolePage, testInfo, 'INT-CON-043-mount');
  } finally {
    await consolePage.close().catch(() => undefined);
  }

  await createVolumeBackupSchedule(page, context, testInfo, instanceName, volumeName);
}
