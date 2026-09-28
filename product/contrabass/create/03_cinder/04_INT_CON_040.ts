import type { BrowserContext, Page, TestInfo } from '@playwright/test';
import { captureStep } from '../../../../common/utils/actions';
import { CINDER_PATHS, CinderPage } from '../../support/cinder';
import {
  assertCinderResourcesClean,
  cinderInstancePrerequisites,
  CINDER_SETTINGS,
  createTrackedCinderResource,
} from '../../support/cinder-data';
import { getIdsEnv, IDS_KEYS, removeIdsEnv, requireIdsEnv, saveIdsEnv, TEST_ENV } from '../../support/env';
import {
  ContrabassResponseError,
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
  switchProject,
} from '../../utils';

/** UI ACTIVE/RUNNING 이후 게스트 로그인 가능까지 여유 (ms). */
const GUEST_BOOT_SETTLE_AFTER_CREATE_MS = 90_000;
const GUEST_BOOT_SETTLE_AFTER_RESTORE_MS = 120_000;

async function waitForGuestBootSettle(page: Page, ms: number): Promise<void> {
  console.log(`[INT_CON_040] 게스트 OS 부팅 대기 ${ms / 1_000}초`);
  await page.waitForTimeout(ms);
}

/** 개별 시나리오(040만) 실행 여부. 스위트(039 직후)가 아니면 소스 인스턴스를 새로 만든다. */
function isIndividual040Run(): boolean {
  if (process.env.PW_INDIVIDUAL_SCENARIO === '1') return true;
  return process.argv.some(arg => /04_INT_CON_040\.spec\.ts/.test(arg));
}

/** 039가 남긴 인스턴스+데이터볼륨이 있을 때만 스위트 재사용. */
function canReuse039SourceInstance(): boolean {
  if (isIndividual040Run()) return false;
  return Boolean(
    getIdsEnv(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME)
    && getIdsEnv(IDS_KEYS.CINDER_DATA_VOLUME_1_NAME)
    && getIdsEnv(IDS_KEYS.CINDER_DATA_VOLUME_2_NAME),
  );
}

async function writeTestFileOnGuest(consolePage: Page): Promise<void> {
  await runGuestConsoleCommands(consolePage, ['mkdir -p /mnt/mydata']);
  await runGuestConsoleCommands(consolePage, ['vi /mnt/mydata/test.txt']);
  await consolePage.waitForTimeout(2_000);
  await consolePage.keyboard.type('i');
  await consolePage.waitForTimeout(500);
  await consolePage.keyboard.type('hello');
  await consolePage.keyboard.press('Escape');
  await consolePage.waitForTimeout(500);
  await consolePage.keyboard.press('Shift+Semicolon');
  await consolePage.keyboard.type('wq');
  await consolePage.keyboard.press('Shift+Digit1');
  await consolePage.keyboard.press('Enter');
  await consolePage.waitForTimeout(2_000);
  await runGuestConsoleCommands(consolePage, ['cat /mnt/mydata/test.txt']);
}

async function runGuestConsoleStep(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
  instanceName: string,
  stepName: string,
  options: {
    login: boolean;
    waitForGuestPrompt: boolean;
    prepare?: (consolePage: Page) => Promise<void>;
    commands?: readonly string[];
  },
): Promise<void> {
  if (options.login && (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword)) {
    throw new Error('INT_CON_040 웹콘솔 확인에는 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  const consolePage = await openInstanceWebConsole(
    page,
    context,
    instanceName,
    undefined,
    options.waitForGuestPrompt,
  );
  try {
    if (options.login) {
      await loginGuestConsole(consolePage, TEST_ENV.guestUsername!, TEST_ENV.guestPassword!);
    }
    if (options.prepare) await options.prepare(consolePage);
    if (options.commands?.length) {
      await runGuestConsoleCommands(consolePage, options.commands);
    }
    await captureStep(consolePage, testInfo, stepName);
  } finally {
    await consolePage.close().catch(() => undefined);
  }
  await page.bringToFront();
}

async function ensureSourceInstance(page: Page, cinder: CinderPage): Promise<{
  instanceName: string;
  createdHere: boolean;
}> {
  if (canReuse039SourceInstance()) {
    const existing = requireIdsEnv(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME);
    removeIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE);
    await cinder.expectInstanceRunning(existing);
    return { instanceName: existing, createdHere: false };
  }

  // 개별 실행·잔여 키만 있는 경우: 기존 ids 키를 지우고 소스 인스턴스를 새로 만든다.
  removeIdsEnv(IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME);
  const data = cinderInstancePrerequisites();
  await cinder.expectPrerequisiteImageAvailable(data.projectName, data.imageName);
  const instanceName = await createTrackedCinderResource(
    IDS_KEYS.CINDER_SINGLE_INSTANCE_NAME,
    'inst-vol',
    name => cinder.createInstance({
      ...data,
      name,
      bootVolumeSizeGiB: CINDER_SETTINGS.bootVolumeSizeGiB,
    }),
  );
  saveIdsEnv(IDS_KEYS.CINDER_040_OWNED_SOURCE, '1');
  await cinder.expectInstanceRunning(instanceName);
  await waitForGuestBootSettle(page, GUEST_BOOT_SETTLE_AFTER_CREATE_MS);
  return { instanceName, createdHere: true };
}

export async function restoreInstanceFromRootSnapshot(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  assertCinderResourcesClean([IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME, IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME]);
  const cinder = new CinderPage(page);
  await switchProject(page, projectName);

  const { instanceName: sourceInstanceName, createdHere } = await ensureSourceInstance(page, cinder);
  await runGuestConsoleStep(
    page,
    context,
    testInfo,
    sourceInstanceName,
    'INT_CON_040-01-write',
    {
      login: createdHere,
      waitForGuestPrompt: createdHere,
      prepare: writeTestFileOnGuest,
    },
  );

  const snapshotName = await createTrackedCinderResource(IDS_KEYS.CINDER_ROOT_SNAPSHOT_NAME, 'snap-root',
    name => createRootSnapshot(cinder, sourceInstanceName, name));
  await cinder.expectSnapshotAvailable(snapshotName);
  const restoredInstanceName = await createTrackedCinderResource(
    IDS_KEYS.CINDER_RESTORED_INSTANCE_NAME,
    'inst-restore',
    name => cinder.createInstanceFromVolumeSnapshot(snapshotName, { name, flavorName, networkName }),
  );
  await cinder.expectInstanceRunning(restoredInstanceName);
  await waitForGuestBootSettle(page, GUEST_BOOT_SETTLE_AFTER_RESTORE_MS);

  await runGuestConsoleStep(
    page,
    context,
    testInfo,
    restoredInstanceName,
    'INT_CON_040-02-read',
    {
      login: true,
      waitForGuestPrompt: true,
      commands: ['cat /mnt/mydata/test.txt'],
    },
  );
  await captureStep(page, testInfo, 'INT_CON_040-success');
}

async function createRootSnapshot(cinder: CinderPage, instanceName: string, snapshotName: string): Promise<void> {
  try {
    await cinder.createSnapshotFromAttachedRootVolume(instanceName, snapshotName);
  } catch (error) {
    if (!(error instanceof ContrabassResponseError) || error.status !== 400
      || !error.message.includes('COMMON_BAD_REQUEST')) throw error;
    console.warn(`[Cinder] ${snapshotName} 스냅샷 생성이 거절되어 목록 확인 후 한 번만 재시도합니다.`);
    if (await cinder.resourceExists(CINDER_PATHS.snapshot, snapshotName)) return;
    await cinder.createSnapshotFromAttachedRootVolume(instanceName, snapshotName);
  }
}
