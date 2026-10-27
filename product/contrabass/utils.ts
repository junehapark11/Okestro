import {
  expect,
  type APIResponse,
  type BrowserContext,
  type Locator,
  type Page,
  type Request,
  type Response,
  type TestInfo,
} from '@playwright/test';

import { basename, extname, resolve } from 'node:path';
import { createWorker, PSM, type Worker } from 'tesseract.js';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../common/utils/actions';
import { debugApi, warn } from '../../common/log/contrabass-run-log';
import { isSuccessfulReturnCode } from './support/api-response';
import {
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  selectedImageName,
  TEST_ENV,
} from './support/env';

export class ContrabassResponseError extends Error {
  constructor(message: string, readonly status: number, readonly returnCode?: string) {
    super(message);
    this.name = 'ContrabassResponseError';
  }
}

export async function assertContrabassResponse(
  response: Response,
  label: string,
): Promise<Record<string, unknown>> {
  if (!response.ok()) {
    throw new ContrabassResponseError(
      `${label} 요청이 실패했습니다. HTTP ${response.status()}: ${(await response.text()).slice(0, 500)}`,
      response.status(),
    );
  }
  const contentType = response.headers()['content-type'] || '';
  if (!contentType.includes('application/json')) return {};
  let payload: Record<string, unknown>;
  try {
    payload = await response.json() as Record<string, unknown>;
  } catch (error) {
    // 화면 전환과 동시에 Chromium이 응답 본문을 폐기하는 경우가 있다. 이 경우에는
    // 이미 확인한 HTTP 2xx와 뒤이은 화면 반영 검증으로 성공 여부를 확정한다.
    if (error instanceof Error && error.message.includes('Network.getResponseBody')) return {};
    throw error;
  }
  const returnCode = payload.returnCode;
  if (!isSuccessfulReturnCode(returnCode)) {
    throw new ContrabassResponseError(`${label} returnCode가 실패입니다: ${JSON.stringify(payload)}`,
      response.status(), String(returnCode));
  }
  return payload;
}

/** CONTRABASS 연결 확인 오버레이가 끝나고 현재 프로젝트 헤더가 안정화될 때까지 기다린다. */
export async function waitForContrabassReady(
  page: Page,
  expectedProject?: string,
): Promise<void> {
  const current = page.locator('.btn-navigator .name-sub').first();
  const connectionCheck = page.getByText(/접속 정보를 확인하고 있습니다\.\s*잠시만 기다려 주세요/).first();

  await expect.poll(async () => {
    const [headerVisible, overlayVisible] = await Promise.all([
      current.isVisible().catch(() => false),
      connectionCheck.isVisible().catch(() => false),
    ]);
    if (!headerVisible || overlayVisible) return false;
    if (!expectedProject) return true;
    return (await current.innerText()).trim() === expectedProject;
  }, {
    timeout: 120_000,
    intervals: [250, 500, 1_000, 2_000],
  }).toBe(true);
}

/**
 * Cloud View 패널이 화면을 가리는 순간에 닫는다.
 * 클릭·입력 직전에 패널이 보이면 핸들러가 닫기 버튼을 누르고, 원래 동작을 다시 시도한다.
 */
export async function installCloudViewDismissHandler(page: Page): Promise<void> {
  const openPanel = page.locator('li.auto-popup [role="switch"]');
  await page.addLocatorHandler(openPanel, async () => {
    try {
      await page.locator('button.btn-cloudview').first().click({ timeout: 5_000 });
      const closeButton = page.locator('.cloudview-btns-close button').first();
      if (await openPanel.first().isVisible().catch(() => false)
        && await closeButton.isVisible().catch(() => false)) {
        await closeButton.click({ timeout: 5_000 });
      }
    } catch (error) {
      /*
       * 핸들러 예외는 원래 동작과 별개로 TC를 실패 처리한다.
       * 그러면 실제 단계가 끝나기 전에 엑셀이 N/A로 저장된다.
       */
      const message = error instanceof Error ? error.message : String(error);
      warn(`Cloud View 패널을 닫지 못했습니다: ${message.split('\n')[0]}`);
    }
  });
}

/** 목록 데이터 로딩 오버레이가 사라질 때까지 기다린다. */
export async function waitForContrabassListReady(page: Page): Promise<void> {
  await expect.poll(async () => page.locator('.ant-spin-blur').count(), {
    timeout: 60_000,
    intervals: [250, 500, 1_000],
  }).toBe(0);
}

/** 배포 버전별 placeholder 차이를 피하기 위해 라벨 다음 숫자 입력을 우선 찾는다. */
export async function numberInputByLabel(
  page: Page,
  label: string | RegExp,
  legacyPlaceholder: string,
): Promise<Locator> {
  const labeledInput = page
    .getByRole('heading', { name: label })
    .first()
    .locator('xpath=following::input[1]');
  if (await labeledInput.isVisible().catch(() => false)) return labeledInput;

  const legacyInput = page.getByPlaceholder(legacyPlaceholder, { exact: true });
  await expect(legacyInput).toBeVisible({ timeout: 10_000 });
  return legacyInput;
}

/** 라벨로 숫자 입력을 찾아 값을 설정하고 실제 반영까지 확인한다. */
export async function fillNumberByLabel(
  page: Page,
  label: string | RegExp,
  legacyPlaceholder: string,
  value: string,
): Promise<void> {
  const input = await numberInputByLabel(page, label, legacyPlaceholder);
  await input.fill(value);
  await input.press('Tab');
  await expect(input).toHaveValue(value);
}

/** CONTRABASS 목록 경로로 이동해 제품·목록 로딩이 끝날 때까지 기다린다. */
export async function openContrabassList(
  page: Page,
  path: string,
  expectedProject?: string,
): Promise<void> {
  await page.goto(path, { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page, expectedProject);
  await waitForContrabassListReady(page).catch(() => undefined);
}

/** 왼쪽 메뉴로 열리는 목록 화면의 그룹·항목·목록 pathname. */
export type ContrabassMenuList = {
  group: string;
  item: string;
  pathPrefix: string;
};

export const CONTRABASS_MENU = {
  project: {
    group: '관리',
    item: '프로젝트',
    pathPrefix: '/contrabass/management/project',
  },
  segment: {
    group: 'VPC',
    item: '세그먼트',
    pathPrefix: '/contrabass/network/network',
  },
  router: {
    group: 'VPC',
    item: '라우터',
    pathPrefix: '/contrabass/network/router',
  },
  securityGroup: {
    group: 'VPC',
    item: '보안 그룹',
    pathPrefix: '/contrabass/network/security-group',
  },
  loadBalancer: {
    group: 'VPC',
    item: '로드밸런서',
    pathPrefix: '/contrabass/network/load-balancer',
  },
  flavor: {
    group: '기본 설정',
    item: '인스턴스 유형',
    pathPrefix: '/contrabass/initialization/flavor',
  },
  host: {
    group: '관리',
    item: '호스트',
    pathPrefix: '/contrabass/management/host',
  },
  keypair: {
    group: '기본 설정',
    item: '키페어',
    pathPrefix: '/contrabass/initialization/key-pair',
  },
  image: {
    group: '기본 설정',
    item: '이미지',
    pathPrefix: '/contrabass/initialization/image',
  },
  volumeGroupType: {
    group: '기본 설정',
    item: '볼륨 그룹 타입',
    pathPrefix: '/contrabass/initialization/volume-group-type',
  },
  volume: {
    group: '스토리지',
    item: '볼륨',
    pathPrefix: '/contrabass/storage/volume',
  },
  volumeType: {
    group: '스토리지',
    item: '볼륨 타입',
    pathPrefix: '/contrabass/storage/volume-type',
  },
  volumeGroup: {
    group: '스토리지',
    item: '볼륨 그룹',
    pathPrefix: '/contrabass/storage/volume-group',
  },
  volumeSnapshot: {
    group: '스토리지',
    item: '볼륨 스냅샷',
    pathPrefix: '/contrabass/storage/volume-snapshot',
  },
  instance: {
    group: '컴퓨트',
    item: '인스턴스',
    pathPrefix: '/contrabass/compute/instance',
  },
  instanceSnapshot: {
    group: '컴퓨트',
    item: '인스턴스 스냅샷',
    pathPrefix: '/contrabass/compute/instance-snapshot',
  },
  serverGroup: {
    group: '기본 설정',
    item: '배치 그룹',
    pathPrefix: '/contrabass/compute/server-group',
  },
} as const satisfies Record<string, ContrabassMenuList>;

function isContrabassListPath(pathname: string, pathPrefix: string): boolean {
  const normalized = pathname.replace(/\/$/, '') || '/';
  const prefix = pathPrefix.replace(/\/$/, '') || '/';
  return normalized === prefix;
}

function isContrabassDetailPath(pathname: string, pathPrefix: string): boolean {
  const normalized = pathname.replace(/\/$/, '') || '/';
  const prefix = pathPrefix.replace(/\/$/, '') || '/';
  if (!normalized.startsWith(`${prefix}/`)) return false;
  const rest = normalized.slice(prefix.length + 1);
  return Boolean(rest) && !rest.includes('/');
}

/** 목록 URL을 왼쪽 메뉴 정의로 변환한다. */
export function contrabassMenuForPath(path: string): ContrabassMenuList {
  const normalized = path.replace(/\/$/, '') || '/';
  const match = Object.values(CONTRABASS_MENU).find(menu => menu.pathPrefix === normalized);
  if (!match) {
    throw new Error(`메뉴 맵에 없는 목록 경로입니다: ${path}`);
  }
  return match;
}

/** 왼쪽 메뉴로 목록에 진입한다. 이미 같은 목록이면 메뉴를 다시 누르지 않는다. */
export async function openContrabassMenuList(
  page: Page,
  menu: ContrabassMenuList,
  expectedProject?: string,
  forceMenuClick = false,
): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (forceMenuClick || !isContrabassListPath(pathname, menu.pathPrefix)) {
    await openMenuGroup(page, menu.group);
    await clickMenuItem(page, menu.item);
  }
  await waitForContrabassReady(page, expectedProject);
  await waitForContrabassListReady(page);
}

/** 현재 화면의 새로고침 버튼을 누른다. 버튼이 없으면 false를 반환한다. */
export async function clickListRefresh(page: Page): Promise<boolean> {
  const semanticRefresh = page.getByRole('button', { name: /새로고침|Refresh/i }).first();
  const legacyRefresh = page
    .locator('button:has(.anticon-reload), button:has(.anticon-sync), button:has(.anticon-redo)')
    .first();
  const refresh = await semanticRefresh.isVisible().catch(() => false)
    ? semanticRefresh
    : legacyRefresh;

  if (
    await refresh.isVisible().catch(() => false)
    && await refresh.isEnabled().catch(() => false)
  ) {
    await refresh.click();
    await waitForContrabassListReady(page);
    return true;
  }

  return false;
}

/** 목록 화면을 갱신한다. 새로고침 버튼이 없으면 현재 왼쪽 메뉴를 다시 누른다. */
async function refreshContrabassMenuList(page: Page): Promise<void> {
  if (await clickListRefresh(page)) return;
  const pathname = new URL(page.url()).pathname;
  const menu = Object.values(CONTRABASS_MENU).find(item => (
    isContrabassListPath(pathname, item.pathPrefix)
  ));
  if (!menu) {
    throw new Error(`새로고침할 CONTRABASS 목록 화면을 확인하지 못했습니다: ${pathname}`);
  }
  await openContrabassMenuList(page, menu, undefined, true);
}

export type ImageUploadOptions = {
  filePath: string;
  imageName: string;
  projectName: string;
  os: string;
  osVersion: string;
  minDisk: string;
  minRam: string;
  diskFormat: string;
};

const IMAGE_LIST_API_PATH = '/v1/contrabass/admin/compute/images';
const IMAGE_UPLOAD_TIMEOUT_MS = 30 * 60_000;

/** ACTIVE가 되면 바로 다음으로 가도록 처음엔 짧게, 이후엔 10초 간격으로 확인한다. */
function imageStatusPollDelayMs(polls: number): number {
  if (polls < 3) return 2_000;
  if (polls < 6) return 5_000;
  return 10_000;
}
const IMAGE_ID_MISSING_MS = 5 * 60_000;
const IMAGE_UPLOAD_GUARD_ID = 'contrabass-image-upload-guard';
const IMAGE_TERMINAL_FAILURE_STATUSES = new Set([
  'error',
  'failed',
  'killed',
  'deleted',
  'deactivated',
  'pending_delete',
]);

type ContrabassImageRecord = {
  id?: string;
  name?: string;
  status?: string;
  projectName?: string;
  diskFormat?: string;
  visibility?: string;
  isProtected?: boolean | string;
};

type ImageListHeaders = Record<string, string>;
type ImageListResponse = Pick<Response, 'status' | 'ok' | 'json' | 'headers' | 'url'>;

class ImageUploadTerminalError extends Error {
  readonly status: string;

  constructor(status: string, record?: ContrabassImageRecord) {
    super(
      `이미지 "${record?.name ?? '(이름 확인 불가)'}" 상태가 ${status}로 종료되었습니다.`,
    );
    this.name = 'ImageUploadTerminalError';
    this.status = status;
  }
}

class ImageStatusTransientError extends Error {
  constructor(message: string, options?: ErrorOptions) {
    super(message, options);
    this.name = 'ImageStatusTransientError';
  }
}

function imageFormItem(
  surface: Locator,
  label: RegExp,
): Locator {
  return surface.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function fillImageField(
  surface: Locator,
  labels: RegExp[],
  value: string,
): Promise<void> {
  for (const label of labels) {
    const direct = surface.getByLabel(label).first();
    if (await direct.isVisible().catch(() => false)) {
      await direct.fill(value);
      return;
    }

    const item = imageFormItem(surface, label);
    const input = item.locator('input:not([type="file"]), textarea').first();
    if (await input.isVisible().catch(() => false)) {
      await input.fill(value);
      return;
    }
  }

  throw new Error(`이미지 업로드 입력 필드를 찾을 수 없습니다: ${labels.map(label => label.toString()).join(', ')}`);
}

async function selectImageOption(
  surface: Locator,
  labels: RegExp[],
  option: string | RegExp,
): Promise<void> {
  const page = surface.page();
  for (const label of labels) {
    const direct = surface.getByRole('combobox', { name: label }).first();
    const item = imageFormItem(surface, label);
    const fallback = item.getByRole('combobox').first()
      .or(item.locator('.ant-select-selector').first())
      .first();
    const combobox = await direct.isVisible().catch(() => false)
      ? direct
      : fallback;

    if (!await combobox.isVisible().catch(() => false)) continue;
    await combobox.click();

    const roleOption = page.getByRole('option', { name: option }).first();
    if (await roleOption.isVisible().catch(() => false)) {
      await roleOption.click();
      return;
    }

    const textOption = page.locator('.ant-select-dropdown:visible .ant-select-item-option')
      .filter({ hasText: option })
      .first();
    if (await textOption.isVisible().catch(() => false)) {
      await textOption.click();
      return;
    }

    const visibleText = page.locator('.ant-select-dropdown:visible')
      .getByText(option, { exact: typeof option === 'string' })
      .first();
    await expect(visibleText).toBeVisible({ timeout: 10_000 });
    await visibleText.click();
    return;
  }

  throw new Error(`이미지 업로드 선택 필드를 찾을 수 없습니다: ${labels.map(label => label.toString()).join(', ')}`);
}

async function setImagePublicVisibility(surface: Locator): Promise<void> {
  const publicRadio = surface.getByRole('radio', { name: /공개|Public/i }).first();
  const publicLabel = surface.getByLabel(/공개|Public/i).first();
  const publicControl = await publicRadio.isVisible().catch(() => false)
    ? publicRadio
    : publicLabel;
  if (await publicControl.isVisible().catch(() => false)) {
    if (!await publicControl.isChecked().catch(() => false)) await publicControl.check();
    return;
  }

  await selectImageOption(surface, [/공유 범위|Visibility/i], /공개|Public/i);
}

async function disableImageProtection(surface: Locator): Promise<void> {
  const checkbox = surface.getByRole('checkbox', { name: /보호|Protected/i }).first();
  const switchControl = surface.getByRole('switch', { name: /보호|Protected/i }).first();
  const labelControl = surface.getByLabel(/보호|Protected/i).first();
  const protectedControl = await checkbox.isVisible().catch(() => false)
    ? checkbox
    : await switchControl.isVisible().catch(() => false)
      ? switchControl
      : labelControl;
  if (!await protectedControl.isVisible().catch(() => false)) return;

  const checked = await protectedControl.isChecked().catch(async () => (
    await protectedControl.getAttribute('aria-checked') === 'true'
  ));
  if (checked) await protectedControl.click();
}

function imageDiskFormat(filePath: string): string {
  switch (extname(filePath).slice(1).toLocaleLowerCase()) {
    case 'qcow2': return 'QCOW2';
    case 'img':
    case 'raw': return 'RAW';
    case 'iso': return 'ISO';
    case 'vmdk': return 'VMDK';
    case 'vhd':
    case 'vhdx': return 'VHD';
    default: throw new Error(`지원하지 않는 이미지 파일 형식입니다: ${basename(filePath)}`);
  }
}

function isImageListRequest(request: Request): boolean {
  try {
    return request.method() === 'GET'
      && new URL(request.url()).pathname === IMAGE_LIST_API_PATH;
  } catch {
    return false;
  }
}

function imageApiHeaders(request: Request): ImageListHeaders {
  const source = request.headers();
  const headers: ImageListHeaders = {};
  for (const name of [
    'accept',
    'accept-language',
    'authorization',
    'x-project-id',
    'x-project-name',
    'x-provider-id',
    'x-provider-name',
  ]) {
    if (source[name]) headers[name] = source[name];
  }
  return headers;
}

export async function captureImageApiHeaders(
  page: Page,
  expectedProject?: string,
): Promise<ImageListHeaders> {
  const maxAttempts = 3;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    const requestPromise = page.waitForRequest(isImageListRequest, {
      timeout: 90_000,
    }).catch(() => undefined);
    await openContrabassMenuList(
      page,
      CONTRABASS_MENU.image,
      expectedProject,
      true,
    );
    let request = await requestPromise;
    // 메뉴 전환이 느려 첫 요청을 놓친 경우 새로고침으로 목록 API를 다시 유도한다.
    if (!request && await clickListRefresh(page)) {
      request = await page.waitForRequest(isImageListRequest, {
        timeout: 60_000,
      }).catch(() => undefined);
    }
    if (request) {
      const headers = imageApiHeaders(request);
      if (!headers.authorization) {
        const accessToken = (await page.context().cookies()).find(cookie => (
          cookie.name === 'accessToken'
        ))?.value;
        if (accessToken) headers.authorization = `Bearer ${accessToken}`;
      }
      if (!headers.authorization) {
        throw new Error('이미지 상태 확인에 필요한 인증 토큰을 확인하지 못했습니다.');
      }
      return headers;
    }
    console.warn(
      `[이미지] 목록 API 헤더 캡처 실패 (${attempt}/${maxAttempts}). 재시도합니다.`,
    );
  }

  // 업로드(INT-CON-004)와 같이 cookie만으로라도 ACTIVE 폴링은 진행한다.
  const accessToken = (await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value;
  if (accessToken) {
    console.warn(
      '[이미지] 목록 API를 가로채지 못해 cookie 인증으로 이미지 상태를 확인합니다.',
    );
    return { authorization: `Bearer ${accessToken}` };
  }
  throw new Error('이미지 상태 확인에 필요한 목록 API 요청을 확인하지 못했습니다.');
}

async function currentImageApiHeaders(
  page: Page,
  baseHeaders: ImageListHeaders,
): Promise<ImageListHeaders> {
  const headers = { ...baseHeaders };
  const accessToken = (await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value;
  if (accessToken) headers.authorization = `Bearer ${accessToken}`;
  return headers;
}

function imageRecord(value: unknown): ContrabassImageRecord | undefined {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return undefined;
  const record = value as Record<string, unknown>;
  return {
    id: typeof record.id === 'string' ? record.id : undefined,
    name: typeof record.name === 'string' ? record.name : undefined,
    status: typeof record.status === 'string' ? record.status : undefined,
    projectName: typeof record.projectName === 'string' ? record.projectName : undefined,
    diskFormat: typeof record.diskFormat === 'string' ? record.diskFormat : undefined,
    visibility: typeof record.visibility === 'string' ? record.visibility : undefined,
    isProtected: typeof record.isProtected === 'boolean' || typeof record.isProtected === 'string'
      ? record.isProtected
      : undefined,
  };
}

async function imageListRecords(
  response: ImageListResponse,
): Promise<ContrabassImageRecord[]> {
  if (response.status() === 401 || response.status() === 403) {
    throw new Error('[Auth] 이미지 상태 확인 중 Contrabass 인증 세션이 만료되었습니다.');
  }
  if (new URL(response.url()).pathname.includes('/login')) {
    throw new Error('[Auth] 이미지 상태 확인 중 Contrabass 인증 세션이 만료되었습니다.');
  }
  if (response.status() === 429 || response.status() >= 500) {
    throw new ImageStatusTransientError(
      `이미지 상태 API가 일시적으로 응답하지 않습니다. HTTP ${response.status()}`,
    );
  }
  if (!response.ok()) {
    throw new Error(`이미지 상태 API 요청이 실패했습니다. HTTP ${response.status()}`);
  }

  const contentType = response.headers()['content-type'] || '';
  if (contentType && !contentType.includes('application/json')) {
    throw new Error(`이미지 상태 API가 JSON이 아닌 응답을 반환했습니다: ${contentType}`);
  }

  const payload = await response.json() as Record<string, unknown>;
  if (!isSuccessfulReturnCode(payload.returnCode)) {
    throw new Error(`이미지 상태 API returnCode가 실패입니다: ${JSON.stringify(payload)}`);
  }
  if (!Array.isArray(payload.data)) {
    throw new Error('이미지 상태 API 응답에 data 목록이 없습니다.');
  }
  return payload.data
    .map(value => imageRecord(value))
    .filter((value): value is ContrabassImageRecord => Boolean(value));
}

async function extendContrabassSessionIfPrompted(page: Page): Promise<void> {
  const dialog = page.getByRole('dialog').filter({ visible: true })
    .filter({ hasText: /로그인 시간이 만료|계속 작업하시려면/ }).last();
  if (!await dialog.isVisible().catch(() => false)) return;
  const extend = dialog.getByRole('button', { name: '연장', exact: true });
  if (!await extend.isVisible().catch(() => false)) return;
  await extend.click();
  await expect(dialog).toBeHidden({ timeout: 10_000 });
}

async function isImageEngineErrorVisible(page: Page): Promise<boolean> {
  return page.getByRole('dialog')
    .filter({ hasText: /CONTRABASS 엔진 연결 오류|엔진에 오류가 발생했습니다/i })
    .first()
    .isVisible()
    .catch(() => false);
}

function imageRecordFromScreen(
  imageId: string,
  imageName: string,
  status: string,
): ContrabassImageRecord | undefined {
  if (status === 'active') return { id: imageId, name: imageName, status };
  if (IMAGE_TERMINAL_FAILURE_STATUSES.has(status)) {
    throw new ImageUploadTerminalError(status, { id: imageId, name: imageName, status });
  }
  return undefined;
}

async function imageStatusOnScreen(
  page: Page,
  imageName: string,
  reopen: boolean,
): Promise<string | undefined> {
  const onImageList = new URL(page.url()).pathname.startsWith(CONTRABASS_MENU.image.pathPrefix);
  if (reopen || !onImageList) {
    await openContrabassList(page, CONTRABASS_MENU.image.pathPrefix);
  } else {
    await refreshContrabassMenuList(page);
  }
  const row = await optionalRow(page, imageName);
  if (!row) return undefined;
  const text = (await row.innerText()).replace(/\s+/g, ' ');
  if (/\bACTIVE\b|활성|사용 가능/.test(text)) return 'active';
  const match = text.match(/\b(queued|saving|uploading|importing|killed|deleted|deactivated|pending_delete|error|failed)\b/i);
  return match?.[1].toLowerCase() ?? 'unknown';
}

export async function waitForImageApiActive(
  page: Page,
  baseHeaders: ImageListHeaders,
  imageId: string,
  imageName: string,
): Promise<ContrabassImageRecord> {
  const deadline = Date.now() + IMAGE_UPLOAD_TIMEOUT_MS;
  let consecutiveTransientErrors = 0;
  let lastStatus = 'not-found';
  let missingSince = 0;
  let followOnScreen = false;
  let polls = 0;

  while (Date.now() < deadline) {
    if (page.isClosed()) {
      throw new Error('[Contrabass] 브라우저 창 또는 탭이 닫혀 현재 시나리오를 중단했습니다.');
    }
    if (await isImageEngineErrorVisible(page)) {
      throw new Error(
        '이미지 상태 확인 중 CONTRABASS 엔진 연결 오류가 표시되었습니다. 엔진 연결 상태와 물리 서버 환경을 확인해 주세요.',
      );
    }

    try {
      await extendContrabassSessionIfPrompted(page);
      if (new URL(page.url()).pathname.includes('/login')) {
        throw new Error('[Auth] 이미지 상태 확인 중 Contrabass 인증 세션이 만료되었습니다.');
      }
      const endpoint = new URL(IMAGE_LIST_API_PATH, page.url());
      endpoint.searchParams.set('size', '2000');
      endpoint.searchParams.set('page', '0');
      let response: ImageListResponse;
      try {
        response = await page.request.get(endpoint.toString(), {
          headers: await currentImageApiHeaders(page, baseHeaders),
          timeout: Math.min(30_000, Math.max(1_000, deadline - Date.now())),
        });
      } catch (error) {
        throw new ImageStatusTransientError(
          '이미지 상태 API 네트워크 요청이 실패했습니다.',
          { cause: error },
        );
      }
      const records = await imageListRecords(response);
      consecutiveTransientErrors = 0;
      const byId = records.find(value => value.id === imageId);
      const byName = records.find(value => value.name === imageName);
      const record = byId ?? byName;
      if (!record) {
        lastStatus = 'not-found';
        if (!followOnScreen) {
          if (missingSince === 0) missingSince = Date.now();
          if (Date.now() - missingSince >= IMAGE_ID_MISSING_MS) {
            const screenStatus = await imageStatusOnScreen(page, imageName, true);
            if (!screenStatus) {
              throw new Error(
                `이미지 "${imageName}"(ID ${imageId})가 목록에 없습니다. 마지막 API 상태: not-found`,
              );
            }
            followOnScreen = true;
            missingSince = 0;
            lastStatus = screenStatus;
            const active = imageRecordFromScreen(imageId, imageName, screenStatus);
            if (active) return active;
          }
        } else {
          const screenStatus = await imageStatusOnScreen(page, imageName, false);
          if (screenStatus) {
            lastStatus = screenStatus;
            const active = imageRecordFromScreen(imageId, imageName, screenStatus);
            if (active) return active;
          }
        }
      } else {
        missingSince = 0;
        if (!byId) {
          console.warn(`[이미지] 생성 응답 ID 대신 이름 "${imageName}"으로 상태를 확인합니다.`);
        }
        lastStatus = record.status?.trim().toLocaleLowerCase() || 'unknown';
        if (lastStatus === 'active') return record;
        if (IMAGE_TERMINAL_FAILURE_STATUSES.has(lastStatus)) {
          throw new ImageUploadTerminalError(lastStatus, record);
        }
      }
    } catch (error) {
      if (error instanceof ImageUploadTerminalError) throw error;
      if (error instanceof Error && /인증 세션이 만료|HTTP (401|403)/.test(error.message)) {
        throw error;
      }
      if (!(error instanceof ImageStatusTransientError)) throw error;
      consecutiveTransientErrors += 1;
      if (consecutiveTransientErrors >= 3) {
        throw new Error(
          `이미지 상태 API를 3회 연속 확인하지 못했습니다. 마지막 상태: ${lastStatus}`,
          { cause: error },
        );
      }
    }

    const remaining = deadline - Date.now();
    if (remaining <= 0) break;
    await new Promise(resolve => setTimeout(
      resolve,
      Math.min(imageStatusPollDelayMs(polls), remaining),
    ));
    polls += 1;
  }

  throw new Error(
    `이미지 "${imageName}"가 30분 안에 ACTIVE가 되지 않았습니다. 마지막 API 상태: ${lastStatus}`,
  );
}

export async function refreshAndFindActiveImage(
  page: Page,
  projectName: string,
  imageName: string,
): Promise<Locator> {
  await openContrabassList(page, CONTRABASS_MENU.image.pathPrefix, projectName);
  const row = await findTableRow(page, imageName);
  await expect(row.getByText(/^(ACTIVE|활성|사용 가능)$/i).first()).toBeVisible();
  return row;
}

async function installImageUploadGuard(page: Page): Promise<void> {
  await page.evaluate((guardId) => {
    if (document.getElementById(guardId) || !document.body) return;

    const guard = document.createElement('div');
    guard.id = guardId;
    guard.tabIndex = 0;
    guard.setAttribute('role', 'alert');
    Object.assign(guard.style, {
      position: 'fixed',
      inset: '0',
      zIndex: '2147483647',
      display: 'flex',
      alignItems: 'flex-start',
      justifyContent: 'center',
      paddingTop: '24px',
      background: 'rgba(15, 23, 42, 0.12)',
      cursor: 'wait',
    });

    const message = document.createElement('div');
    message.textContent = '이미지 업로드 중입니다. ACTIVE 상태가 될 때까지 페이지를 조작하지 마세요.';
    Object.assign(message.style, {
      padding: '12px 20px',
      borderRadius: '8px',
      background: '#111827',
      color: '#ffffff',
      fontSize: '14px',
      fontWeight: '600',
      boxShadow: '0 4px 16px rgba(0, 0, 0, 0.25)',
    });
    guard.append(message);

    const stopEvent = (event: Event) => {
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    const stopKeyboard = (event: KeyboardEvent) => stopEvent(event);
    guard.addEventListener('click', stopEvent, true);
    guard.addEventListener('pointerdown', stopEvent, true);
    guard.addEventListener('mousedown', stopEvent, true);
    document.addEventListener('keydown', stopKeyboard, true);
    document.addEventListener('keypress', stopKeyboard, true);
    document.addEventListener('keyup', stopKeyboard, true);
    document.addEventListener('submit', stopEvent, true);
    document.body.append(guard);
    guard.focus();

    const windowWithCleanup = window as unknown as Record<string, unknown>;
    windowWithCleanup[`__${guardId}_cleanup`] = () => {
      document.removeEventListener('keydown', stopKeyboard, true);
      document.removeEventListener('keypress', stopKeyboard, true);
      document.removeEventListener('keyup', stopKeyboard, true);
      document.removeEventListener('submit', stopEvent, true);
      guard.remove();
      delete windowWithCleanup[`__${guardId}_cleanup`];
    };
  }, IMAGE_UPLOAD_GUARD_ID);
}

async function removeImageUploadGuard(page: Page): Promise<void> {
  await page.evaluate((guardId) => {
    const windowWithCleanup = window as unknown as Record<string, unknown>;
    const cleanup = windowWithCleanup[`__${guardId}_cleanup`];
    if (typeof cleanup === 'function') cleanup();
    document.getElementById(guardId)?.remove();
  }, IMAGE_UPLOAD_GUARD_ID).catch(() => undefined);
}

async function startImageUploadGuard(page: Page): Promise<() => Promise<void>> {
  let disposed = false;
  const applyGuard = () => {
    if (!disposed) void installImageUploadGuard(page).catch(() => undefined);
  };
  page.on('domcontentloaded', applyGuard);
  await installImageUploadGuard(page);

  return async () => {
    disposed = true;
    page.off('domcontentloaded', applyGuard);
    await removeImageUploadGuard(page);
  };
}

function imageUploadIdFromUrl(url: string): string | undefined {
  try {
    const pathParts = new URL(url).pathname.split('/');
    const fileIndex = pathParts.indexOf('file');
    return fileIndex > 0 ? pathParts[fileIndex - 1] : undefined;
  } catch {
    return undefined;
  }
}

function isImageFileUploadRequest(request: Request): boolean {
  try {
    return request.method() === 'PUT'
      && /^\/v1\/contrabass\/admin\/compute\/images\/[^/]+\/file$/.test(
        new URL(request.url()).pathname,
      );
  } catch {
    return false;
  }
}

/** 파일 PUT 응답과 requestfailed를 함께 기다려 취소·네트워크 실패를 즉시 보고한다. */
function waitForImageFileUploadResponse(
  page: Page,
  timeout: number,
): { promise: Promise<Response>; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  let settled = false;
  let resolveWaiter!: (response: Response) => void;
  let rejectWaiter!: (error: Error) => void;

  const cleanup = () => {
    if (timer) clearTimeout(timer);
    page.off('response', onResponse);
    page.off('requestfailed', onRequestFailed);
  };
  const onResponse = (response: Response) => {
    if (settled || !isImageFileUploadRequest(response.request())) return;
    settled = true;
    cleanup();
    resolveWaiter(response);
  };
  const onRequestFailed = (request: Request) => {
    if (settled || !isImageFileUploadRequest(request)) return;
    settled = true;
    cleanup();
    rejectWaiter(new Error(
      `이미지 파일 업로드 요청이 실패했습니다: ${request.failure()?.errorText ?? '알 수 없는 네트워크 오류'}`,
    ));
  };

  const promise = new Promise<Response>((resolve, reject) => {
    resolveWaiter = resolve;
    rejectWaiter = reject;
  });
  // 클릭 전에 제출 버튼을 찾지 못하는 경우에도 취소된 waiter의 rejection을 소비한다.
  void promise.catch(() => undefined);
  page.on('response', onResponse);
  page.on('requestfailed', onRequestFailed);
  timer = setTimeout(() => {
    if (settled) return;
    settled = true;
    cleanup();
    rejectWaiter(new Error('이미지 파일 업로드가 30분 안에 완료되지 않았습니다.'));
  }, timeout);

  return {
    promise,
    cancel: () => {
      if (settled) return;
      settled = true;
      cleanup();
      rejectWaiter(new Error('이미지 파일 업로드 대기를 취소했습니다.'));
    },
  };
}

/** 이미지 생성 화면에서 파일과 메타데이터를 입력하고 ACTIVE 상태까지 검증한다. */
export async function createImageUpload(
  page: Page,
  testInfo: TestInfo,
  options: ImageUploadOptions,
): Promise<void> {
  const expectedFormat = imageDiskFormat(options.filePath);
  const selectedFormat = options.diskFormat || expectedFormat;
  if (expectedFormat !== selectedFormat) {
    throw new Error(`이미지 포맷이 파일 확장자와 일치하지 않습니다: ${expectedFormat} != ${selectedFormat}`);
  }

  const listHeaders = await captureImageApiHeaders(page, options.projectName);
  await clickListCreate(page);
  const surface = await waitForCreateSurface(page, /이미지 생성|Create Image/i);

  await fillImageField(surface, [/^이름$|이미지명|Image Name/i], options.imageName);
  const description = surface.getByPlaceholder(/설명/).first();
  if (await description.isVisible().catch(() => false)) await description.fill('BQA Test Image Upload');

  const projectItem = imageFormItem(surface, /소유 프로젝트|Project/i);
  const projectControl = projectItem.getByRole('combobox').first();
  if (await projectControl.isVisible().catch(() => false)
    && await projectControl.isEnabled().catch(() => false)) {
    await selectImageOption(surface, [/소유 프로젝트|Project/i], options.projectName);
  } else {
    await expect(projectItem).toContainText(options.projectName);
  }
  await selectImageOption(surface, [/^포맷|Disk Format/i], new RegExp(expectedFormat, 'i'));
  await selectImageOption(surface, [/^OS Version$|OS 버전|OS version/i], options.osVersion).catch(async () => {
    await fillImageField(surface, [/^OS Version$|OS 버전|OS version/i], options.osVersion);
  });
  await selectImageOption(surface, [/^OS(?! Version)|운영 체제|운영체제|Operating System/i], options.os).catch(async () => {
    await fillImageField(surface, [/^OS(?! Version)|운영 체제|운영체제|Operating System/i], options.os);
  });
  await fillImageField(surface, [/시스템 디스크 최솟값|최소 디스크|Min(?:imum)? Disk/i], options.minDisk);
  await fillImageField(surface, [/메모리 최솟값|최소 메모리|Min(?:imum)? (?:RAM|Memory)/i], options.minRam);

  await setImagePublicVisibility(surface);
  await disableImageProtection(surface);

  const fileInput = surface.locator('input[type="file"]').first();
  await expect(fileInput).toHaveCount(1, { timeout: 15_000 });
  await fileInput.setInputFiles(options.filePath);

  const metadataResponsePromise = page.waitForResponse(
    response => response.request().method() === 'POST'
      && new URL(response.url()).pathname === IMAGE_LIST_API_PATH,
    { timeout: IMAGE_UPLOAD_TIMEOUT_MS },
  );
  const fileUploadWaiter = waitForImageFileUploadResponse(
    page,
    IMAGE_UPLOAD_TIMEOUT_MS,
  );

  try {
    await clickCreateSubmitInSurface(surface);
  } catch (error) {
    fileUploadWaiter.cancel();
    throw error;
  }
  const stopInput = await startImageUploadGuard(page);

  try {
    const metadataResponse = await metadataResponsePromise;
    const metadata = await assertContrabassResponse(metadataResponse, '이미지 생성');
    const metadataRecord = imageRecord(metadata.data);
    const imageId = metadataRecord?.id;
    if (!imageId || metadataRecord?.name !== options.imageName) {
      throw new Error(
        `이미지 생성 응답에서 이름 또는 ID를 확인하지 못했습니다: ${JSON.stringify(metadataRecord)}`,
      );
    }
    const initialStatus = metadataRecord.status?.trim().toLocaleLowerCase();
    if (!initialStatus || IMAGE_TERMINAL_FAILURE_STATUSES.has(initialStatus)) {
      throw new Error(
        `이미지 생성 응답의 초기 상태가 올바르지 않습니다: ${initialStatus ?? '(없음)'}`,
      );
    }

    // POST로 이미지 리소스가 만들어진 즉시 이름을 보존해 QUEUED 고착도 추적할 수 있게 한다.
    saveIdsEnv(IDS_KEYS.UPLOADED_IMAGE_NAME, options.imageName);

    const fileUploadResponse = await fileUploadWaiter.promise;
    const uploadedId = imageUploadIdFromUrl(fileUploadResponse.url());
    if (uploadedId !== imageId) {
      throw new Error(`이미지 파일 업로드 대상 ID가 일치하지 않습니다: ${uploadedId ?? '(확인 불가)'} != ${imageId}`);
    }
    if (!fileUploadResponse.ok()) {
      throw new Error(`이미지 파일 업로드가 실패했습니다. HTTP ${fileUploadResponse.status()}`);
    }

    let activeRecord: ContrabassImageRecord;
    try {
      activeRecord = await waitForImageApiActive(
        page,
        listHeaders,
        imageId,
        options.imageName,
      );
    } catch (error) {
      if (error instanceof ImageUploadTerminalError) {
        await stopInput();
        await page.reload({ waitUntil: 'domcontentloaded' });
        await waitForContrabassReady(page, options.projectName);
        await waitForContrabassListReady(page);
      }
      throw error;
    }

    await stopInput();
    // ACTIVE 확인 이후에만 페이지를 한 번 갱신해 최종 상태를 UI에서도 검증한다.
    const row = await refreshAndFindActiveImage(page, options.projectName, options.imageName);
    const rowText = await row.innerText();
    await expect(
      row.getByText(options.projectName, { exact: true }).first(),
    ).toBeVisible();
    await expect(
      row.getByText(new RegExp(`^${expectedFormat}$`, 'i')).first(),
    ).toBeVisible();
    await expect(
      row.getByText(/^(public|공개)$/i).first(),
    ).toBeVisible();

    const apiFormat = activeRecord.diskFormat?.trim().toLocaleLowerCase();
    if (apiFormat && apiFormat !== expectedFormat.toLocaleLowerCase()) {
      throw new Error(`API에서 확인한 이미지 포맷이 일치하지 않습니다: ${apiFormat} != ${expectedFormat.toLocaleLowerCase()}`);
    }
    const protectedValue = String(activeRecord.isProtected ?? '').toLocaleLowerCase();
    if (protectedValue === 'true') {
      throw new Error('API에서 확인한 이미지 보호 설정이 해제되지 않았습니다.');
    }
    if (!rowText.trim()) {
      throw new Error('이미지 목록에서 생성된 이미지 행을 읽지 못했습니다.');
    }

    const tcId = testInfo.title.split('|')[0]?.trim() || 'INT-CON-004';
    await captureStep(page, testInfo, `${tcId}-success`);
  } finally {
    fileUploadWaiter.cancel();
    await stopInput();
  }
}

export async function findTableRow(page: Page, name: string): Promise<Locator> {
  await applySearch(page, name);
  const row = page.locator('tbody tr').filter({ hasText: name }).first();
  await expect(row).toBeVisible({ timeout: 20_000 });
  return row;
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

export async function waitForTableStatus(
  page: Page,
  path: string,
  name: string,
  expected: RegExp,
  timeout = 10 * 60_000,
  intervals = [2_000, 5_000, 10_000, 15_000],
): Promise<string> {
  const menu = contrabassMenuForPath(path);
  await openContrabassMenuList(page, menu);
  return waitForListRowStatus(page, name, expected, timeout, intervals);
}

/** 테이블 행의 radio를 우선 선택하고, 없는 화면에서는 행 자체를 선택한다. */
export async function selectTableRow(
  row: Locator,
): Promise<void> {
  await expect(row).toBeVisible({ timeout: 20_000 });
  const radio = row.getByRole('radio').first();
  if (await radio.count() > 0) {
    await radio.check({ force: true });
    await expect(radio).toBeChecked();
    return;
  }
  await row.click();
}

/** 체크박스 행을 요청한 상태로 맞춘다. */
export async function setTableRowChecked(
  row: Locator,
  checked: boolean,
): Promise<void> {
  const roleCheckbox = row.getByRole('checkbox').first();
  const checkbox = await roleCheckbox.count() > 0
    ? roleCheckbox
    : row.locator('input[type="checkbox"]').first();
  await expect(checkbox).toBeVisible({ timeout: 15_000 });
  if (checked) {
    await checkbox.check({ force: true });
    await expect(checkbox).toBeChecked();
  } else {
    await checkbox.uncheck({ force: true });
    await expect(checkbox).not.toBeChecked();
  }
}

/** 가상 스크롤을 사용하는 Ant Select에서도 표시 이름으로 옵션을 선택한다. */
export async function selectDropdownOption(
  selector: Locator,
  option: string | RegExp,
): Promise<void> {
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = selector.page();
  const dropdown = page.locator('.ant-select-dropdown:visible').last();
  await expect(dropdown).toBeVisible({ timeout: 10_000 });
  const holder = dropdown.locator('.rc-virtual-list-holder').first();

  for (let attempt = 0; attempt < 40; attempt += 1) {
    const roleOption = dropdown.getByRole('option', { name: option }).first();
    if (await roleOption.isVisible().catch(() => false)) {
      await roleOption.click();
      await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
      return;
    }

    const fallbackOption = dropdown
      .locator('.ant-select-item-option')
      .filter({ hasText: option })
      .first();
    if (await fallbackOption.isVisible().catch(() => false)) {
      await fallbackOption.click();
      await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
      return;
    }
    if (await holder.isVisible().catch(() => false)) {
      await holder.evaluate((element: HTMLElement) => {
        element.scrollTop = Math.min(
          element.scrollTop + Math.max(element.clientHeight - 32, 32),
          element.scrollHeight,
        );
      });
    } else {
      await page.keyboard.press('ArrowDown');
    }
    await page.waitForTimeout(100);
  }

  throw new Error(`드롭다운 옵션을 찾지 못했습니다: ${String(option)}`);
}

export async function openInstanceList(page: Page): Promise<void> {
  await openInstanceListByMenu(page);
}

/** 왼쪽 메뉴를 이용해 인스턴스 목록으로 이동한다. */
export async function openInstanceListByMenu(page: Page): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.instance);
}

/** 왼쪽 메뉴를 이용해 CONTRABASS 대시보드로 이동한다. */
export async function openContrabassDashboardByMenu(page: Page): Promise<void> {
  const pathname = new URL(page.url()).pathname.replace(/\/$/, '');
  if (pathname !== '/contrabass/dashboard') {
    await clickMenuItem(page, '대시보드');
  }
  await waitForContrabassReady(page);
  await expect(page.getByText(/가상\s*자원\s*개요|Virtual\s*Resource/i).first())
    .toBeVisible({ timeout: 60_000 });
}

export async function findInstanceRow(
  page: Page,
  instanceName: string,
): Promise<Locator> {
  await openInstanceListByMenu(page);
  return findTableRow(page, instanceName);
}

/** 인스턴스 상세로 진입한 뒤 표시 문구를 기준으로 탭을 연다. */
export async function openInstanceDetailTab(
  page: Page,
  instanceName: string,
  tabName: string | RegExp,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  const link = row.getByRole('link', { name: instanceName, exact: true }).first();
  await expect(link).toBeVisible({ timeout: 20_000 });
  await link.click();

  const roleTab = page.getByRole('tab', { name: tabName }).first();
  const textTab = page.getByText(tabName, { exact: true }).filter({ visible: true }).first();
  const tab = await roleTab.isVisible().catch(() => false) ? roleTab : textTab;
  await expect(tab).toBeVisible({ timeout: 30_000 });
  await tab.click();
  await waitForContrabassListReady(page).catch(() => undefined);
}

async function clickMetricRefresh(page: Page): Promise<void> {
  const semanticRefresh = page
    .getByRole('button', { name: /refresh.*기준|기준.*refresh|기준/i })
    .filter({ visible: true })
    .first();
  const textRefresh = page
    .locator('button')
    .filter({ hasText: /기준/ })
    .filter({ has: page.getByText('refresh', { exact: true }) })
    .filter({ visible: true })
    .first();
  const refresh = await semanticRefresh.isVisible().catch(() => false)
    ? semanticRefresh
    : textRefresh;

  await expect(refresh).toBeVisible({ timeout: 30_000 });
  await expect(refresh).toBeEnabled({ timeout: 60_000 });
  await refresh.click();
  await expect(refresh).toBeEnabled({ timeout: 60_000 });
  await expect.poll(async () => page.locator('.ant-card-loading:visible').count(), {
    timeout: 60_000,
    intervals: [250, 500, 1_000],
    message: '인스턴스 모니터링 지표 새로고침이 완료되어야 합니다.',
  }).toBe(0);
}

/** 인스턴스 모니터링 화면의 기준 시각 옆 새로고침 버튼을 실제 클릭한다. */
export async function refreshInstanceMonitoring(page: Page): Promise<void> {
  await clickMetricRefresh(page);
}

/** 대시보드의 기준 시각 옆 새로고침 버튼을 실제 클릭한다. */
export async function refreshContrabassDashboard(page: Page): Promise<void> {
  await clickMetricRefresh(page);
}

/** 인스턴스 작업 메뉴의 전원 동작을 실행하고 목표 상태까지 기다린다. */
export async function performInstancePowerAction(
  page: Page,
  instanceName: string,
  action: RegExp,
  responsePath: RegExp,
  expectedStatus: RegExp,
): Promise<void> {
  const row = await findInstanceRow(page, instanceName);
  await openRowAction(page, row, action);
  const responsePromise = page.waitForResponse(response => (
    ['POST', 'PUT'].includes(response.request().method())
    && responsePath.test(response.url())
    && response.status() !== 401
  ), { timeout: 45_000 });
  await confirmVisibleModal(page);
  await assertContrabassResponse(await responsePromise, `${instanceName} ${action}`);
  await waitForInstanceStatus(page, instanceName, expectedStatus, 5 * 60_000);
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

/** 인스턴스 목록 행에서 헤더 이름을 기준으로 호스트 값을 읽는다. */
export async function readInstanceHost(page: Page, row: Locator): Promise<string> {
  await expect(row).toBeVisible({ timeout: 20_000 });
  const table = page.locator('table').filter({ has: row }).first();
  await expect(table).toBeVisible({ timeout: 20_000 });
  const headers = (await table.locator('thead th').allInnerTexts())
    .map(header => header.replace(/\s+/g, ' ').trim());
  const hostColumnIndex = headers.findIndex(header => /^호스트$|^Host$/i.test(header));
  if (hostColumnIndex < 0) {
    throw new Error(`인스턴스 목록에서 호스트 열을 찾지 못했습니다: ${headers.join(' | ')}`);
  }
  const host = (await row.locator('td').nth(hostColumnIndex).innerText())
    .replace(/\s+/g, ' ')
    .trim();
  if (!host || host === '-') {
    throw new Error('인스턴스의 호스트 정보가 비어 있습니다.');
  }
  return host;
}

/** 마이그레이션 후 ACTIVE/RUNNING 상태와 호스트 변경을 함께 기다린다. */
export async function waitForInstanceHostChange(
  page: Page,
  instanceName: string,
  previousHost: string,
  timeout = 10 * 60_000,
): Promise<{ host: string; row: Locator }> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  let changedHost = '';
  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, instanceName);
    if (!row) return false;
    const rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${instanceName} entered an error state: ${rowText}`);
    }
    if (!/ACTIVE|활성/i.test(rowText) || !/RUNNING|실행|가동/i.test(rowText)) {
      return false;
    }
    const host = await readInstanceHost(page, row);
    if (host === previousHost) return false;
    changedHost = host;
    return true;
  }, {
    timeout,
    intervals: [30_000],
    message: `${instanceName}의 호스트가 ${previousHost}에서 변경되지 않았습니다.`,
  }).toBe(true);

  return {
    host: changedHost,
    row: await findTableRow(page, instanceName),
  };
}

export async function waitForInstanceStatus(
  page: Page,
  instanceName: string,
  expected: RegExp,
  timeout = 10 * 60_000,
): Promise<string> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  let rowText = '';
  await expect.poll(async () => {
    // 목록의 실시간 상태 갱신을 사용하며, 동일한 검색 조건은 다시 등록하지 않는다.
    const row = await optionalRow(page, instanceName);
    if (!row) return '';
    rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText) && !expected.test(rowText)) {
      throw new Error(`${instanceName} entered an error state: ${rowText}`);
    }
    return rowText;
  }, {
    timeout,
    intervals: [30_000],
    message: `${instanceName} 상태가 ${String(expected)}로 변경되지 않았습니다.`,
  }).toMatch(expected);
  return rowText;
}

/** 인스턴스 사양 변경 후 ACTIVE 상태와 대상 인스턴스 유형 반영을 함께 기다린다. */
export async function waitForInstanceFlavor(
  page: Page,
  instanceName: string,
  flavorName: string,
  timeout = 10 * 60_000,
): Promise<Locator> {
  if (!new URL(page.url()).pathname.startsWith('/contrabass/compute/instance')) {
    await openInstanceListByMenu(page);
  }

  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, instanceName);
    if (!row) return false;
    const rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${instanceName} entered an error state: ${rowText}`);
    }
    return /ACTIVE|활성/i.test(rowText) && rowText.includes(flavorName);
  }, {
    timeout,
    intervals: [30_000],
    message: `${instanceName}의 인스턴스 유형이 ${flavorName}(으)로 변경되지 않았습니다.`,
  }).toBe(true);

  return findTableRow(page, instanceName);
}

/** 인스턴스 작업 메뉴에서 웹 콘솔을 열고 noVNC 입력 화면을 준비한다. */
export async function openInstanceWebConsole(
  page: Page,
  context: BrowserContext,
  instanceName: string,
  instanceRow?: Locator,
  waitForGuestPrompt = true,
): Promise<Page> {
  if (!instanceRow) {
    await openInstanceListByMenu(page);
  }
  const row = instanceRow ?? await findTableRow(page, instanceName);
  await expect(row).toContainText(/ACTIVE|활성/i);
  await openRowAction(page, row, /웹 콘솔/);

  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });

  const remoteConsoleResponsePromise = page.waitForResponse(response => {
    try {
      return response.request().method() === 'POST'
        && new URL(response.url()).pathname.endsWith('/remote-consoles');
    } catch {
      return false;
    }
  }, { timeout: 60_000 });
  const popupPromise = page
    .waitForEvent('popup', { timeout: 60_000 })
    .catch(() => undefined);
  await modal.getByRole('button', { name: /확인|Confirm/ }).last().click();

  let remoteConsoleResponse: Response;
  try {
    remoteConsoleResponse = await remoteConsoleResponsePromise;
  } catch {
    const popup = await popupPromise;
    await popup?.close().catch(() => undefined);
    throw new Error(
      `${instanceName} 원격 콘솔 API가 60초 안에 응답하지 않았습니다.`,
    );
  }
  if (!remoteConsoleResponse.ok()) {
    void popupPromise.then(popup => popup?.close().catch(() => undefined));
    throw new Error(
      `${instanceName} 원격 콘솔 API 요청이 실패했습니다. HTTP ${remoteConsoleResponse.status()}`,
    );
  }
  const remoteConsolePayload = await remoteConsoleResponse.json() as Record<string, unknown>;
  if (!isSuccessfulReturnCode(remoteConsolePayload.returnCode)) {
    void popupPromise.then(popup => popup?.close().catch(() => undefined));
    throw new Error(
      `${instanceName} 원격 콘솔 API returnCode가 실패입니다: ${JSON.stringify(remoteConsolePayload.returnCode)}`,
    );
  }

  const consolePage = await popupPromise;
  if (!consolePage) {
    throw new Error(
      `${instanceName} 원격 콘솔 API는 성공했지만 새 콘솔 창이 60초 안에 열리지 않았습니다.`,
    );
  }
  await consolePage.waitForLoadState('domcontentloaded');
  await focusGuestConsole(consolePage);

  const advancedByRole = consolePage
    .getByRole('button', { name: /고급|Advanced/ })
    .first();
  const advanced = await advancedByRole.isVisible().catch(() => false)
    ? advancedByRole
    : consolePage.locator('#details-button').first();
  if (await advanced.isVisible().catch(() => false)) {
    await advanced.click();

    const proceedByText = consolePage
      .getByText(/안전하지 않음|Proceed.*unsafe/i)
      .first();
    const proceed = await proceedByText.isVisible().catch(() => false)
      ? proceedByText
      : consolePage.locator('#proceed-link').first();
    await expect(proceed).toBeVisible({ timeout: 10_000 });
    await proceed.click();
    await consolePage.waitForLoadState('domcontentloaded');
    await focusGuestConsole(consolePage);
  }

  await connectNoVncIfNeeded(consolePage);
  await focusGuestConsole(consolePage);
  // 최초 진입 시 noVNC canvas가 게스트 login 프롬프트보다 먼저 표시될 수 있다.
  // 같은 TC에서 이미 로그인한 뒤 재진입할 때는 기다리지 않는다.
  if (waitForGuestPrompt) {
    await waitForGuestPromptReady(consolePage, 120_000);
  }
  await focusGuestConsole(consolePage);
  return consolePage;
}

async function waitForGuestPromptReady(consolePage: Page, timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  let state: 'shell' | 'login' | 'password' | 'unknown' = 'unknown';
  while (Date.now() < deadline) {
    state = guestConsoleState(await readGuestConsoleText(consolePage));
    if (state === 'login' || state === 'password' || state === 'shell') return;
    await consolePage.waitForTimeout(1_000);
  }
  throw new Error(
    `게스트 콘솔 프롬프트가 ${Math.round(timeoutMs / 1000)}초 안에 나타나지 않았습니다. 마지막 상태: ${state}`,
  );
}

/**
 * 306은 #noVNC_connect_button을 보여주고, PS는 버튼 없이 캔버스로 바로 들어간다.
 * 캔버스가 버튼 아래에 겹쳐 있을 수 있으므로 버튼을 먼저 확인한다.
 */
async function clickNoVncConnect(connect: Locator): Promise<void> {
  try {
    await connect.click({ timeout: 5_000 });
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (!/outside of the viewport/i.test(message)) throw error;
    await connect.evaluate((element: HTMLElement) => element.click());
  }
}

async function connectNoVncIfNeeded(consolePage: Page): Promise<void> {
  const connect = consolePage.locator('#noVNC_connect_button');
  const canvas = consolePage.locator(
    '#noVNC_container canvas, canvas.noVNC_canvas, canvas, #noVNC_canvas',
  ).first();

  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    if (await connect.isVisible().catch(() => false)) {
      await clickNoVncConnect(connect);
      break;
    }
    if (await canvas.isVisible().catch(() => false)) {
      // 306에서 캔버스보다 연결 버튼이 늦게 그려지는 경우를 한 번 더 본다.
      const lateConnect = await connect
        .waitFor({ state: 'visible', timeout: 2_000 })
        .then(() => true)
        .catch(() => false);
      if (lateConnect) await clickNoVncConnect(connect);
      break;
    }
    await consolePage.waitForTimeout(300);
  }

  await expect(canvas).toBeVisible({ timeout: 30_000 });
}

async function focusGuestConsole(consolePage: Page): Promise<void> {
  await consolePage.bringToFront();
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  if (!await canvas.isVisible().catch(() => false)) return;

  // 좌상단 강제 클릭은 noVNC 툴바(Esc 등 특수키 버튼)를 누를 수 있어 포커스만 준다.
  await canvas.focus().catch(() => undefined);
  const focused = await canvas.evaluate(element => element === document.activeElement).catch(() => false);
  if (!focused) {
    // 포커스가 안 잡히면 다른 요소에 가려지지 않은 경우에만 canvas 중앙을 클릭한다.
    await canvas.click({ timeout: 3_000 }).catch(() => undefined);
  }
}

// OCR 영어 언어 파일(eng.traineddata, tesseract.js 기본 4.0.0_best_int)은 저장소에 포함해 폐쇄망·배포본에서도 내려받지 않고 쓴다.
const CONSOLE_OCR_LANG = resolve(process.cwd(), 'product/contrabass/ocr');
const CONSOLE_OCR_CACHE = resolve(process.cwd(), 'node_modules/.cache/tesseract');
const CONSOLE_FAILURE = /login incorrect|no such file|command not found/i;
const CONSOLE_EXPECTATION: Record<string, RegExp> = {
  lsblk: /disk|part/i,
  'cat /mnt/mydata/test.txt': /hello/i,
  'cat /mnt/mydata/mat.txt': /multiattach/i,
};

let consoleOcrWorker: Promise<Worker> | undefined;

function guestConsoleOcr(): Promise<Worker> {
  consoleOcrWorker ??= (async () => {
    const worker = await createWorker('eng', 1, {
      cachePath: CONSOLE_OCR_CACHE,
      langPath: CONSOLE_OCR_LANG,
      gzip: false,
    });
    await worker.setParameters({ tessedit_pageseg_mode: PSM.SINGLE_BLOCK });
    return worker;
  })();
  return consoleOcrWorker;
}

function consoleLines(text: string): string[] {
  return text.split('\n').map(line => line.trim()).filter(Boolean);
}

function guestConsoleState(text: string): 'shell' | 'login' | 'password' | 'unknown' {
  const last = consoleLines(text).at(-1) ?? '';
  if (/password\s*:/i.test(last)) return 'password';
  if (/login\s*:/i.test(last)) return 'login';
  // OCR이 root를 ront처럼 읽어도 프롬프트의 @는 남는다. Password: 에는 @가 없다.
  if (last.includes('@')) return 'shell';
  return 'unknown';
}

function levenshtein(left: string, right: string): number {
  const rows = Array.from({ length: left.length + 1 }, (_, index) => [index]);
  for (let column = 1; column <= right.length; column += 1) rows[0][column] = column;
  for (let row = 1; row <= left.length; row += 1) {
    for (let column = 1; column <= right.length; column += 1) {
      const cost = left[row - 1] === right[column - 1] ? 0 : 1;
      rows[row][column] = Math.min(
        rows[row - 1][column] + 1,
        rows[row][column - 1] + 1,
        rows[row - 1][column - 1] + cost,
      );
    }
  }
  return rows[left.length][right.length];
}

function fuzzyIncludes(haystack: string, needle: string): boolean {
  const normalized = haystack
    .toLowerCase()
    .replace(/1/g, 'l')
    .replace(/0/g, 'o')
    .replace(/_+(?=\s|$)/g, '');
  const expected = needle.toLowerCase();
  if (normalized.includes(expected)) return true;
  const allowed = expected.length <= 6 ? 1 : 2;
  return normalized.split(/[^a-z0-9./_-]+/).some(word => levenshtein(word, expected) <= allowed);
}

async function readGuestConsoleText(consolePage: Page): Promise<string> {
  const canvas = consolePage.locator('canvas, #noVNC_canvas').first();
  const image = await canvas.screenshot({ type: 'png' }).catch(() => consolePage.screenshot({ type: 'png' }));
  const worker = await guestConsoleOcr();
  const { data } = await worker.recognize(image);
  return data.text;
}

async function waitForGuestConsoleState(
  consolePage: Page,
  timeoutMs: number,
): Promise<'shell' | 'login' | 'password' | 'unknown'> {
  const deadline = Date.now() + timeoutMs;
  let state: 'shell' | 'login' | 'password' | 'unknown' = 'unknown';
  while (Date.now() < deadline) {
    state = guestConsoleState(await readGuestConsoleText(consolePage));
    if (state !== 'unknown') return state;
    await consolePage.waitForTimeout(1_000);
  }
  return state;
}

async function typeVisibleConsoleText(consolePage: Page, text: string): Promise<void> {
  const token = text.split(/\s+/)[0] ?? text;
  let lastLine = '';
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    await typeGuestConsoleCommand(consolePage, text);
    await consolePage.waitForTimeout(500);
    const lines = consoleLines(await readGuestConsoleText(consolePage));
    lastLine = lines.at(-1) ?? '';
    if (fuzzyIncludes(lines.slice(-3).join(' '), token)) return;
    await consolePage.keyboard.press('Control+u');
    await consolePage.waitForTimeout(300);
  }
  throw new Error(`콘솔 입력 "${text}"가 화면에 보이지 않습니다. 마지막 줄: ${lastLine}`);
}

function consoleExpectation(command: string): RegExp | undefined {
  const direct = CONSOLE_EXPECTATION[command];
  if (direct) return direct;
  const parts = command.split(/\s*&&\s*/);
  for (let index = parts.length - 1; index >= 0; index -= 1) {
    const expected = CONSOLE_EXPECTATION[parts[index]?.trim() ?? ''];
    if (expected) return expected;
  }
  return undefined;
}

function idleShellPrompt(line: string): boolean {
  return /@\S.*[#\$]\s*$/.test(line);
}

function chainMarkerPrinted(lines: string[]): boolean {
  for (let index = lines.length - 1; index >= 1; index -= 1) {
    if (!idleShellPrompt(lines[index] ?? '')) continue;
    const previous = lines[index - 1] ?? '';
    return /CINDER[_ ]?OK/i.test(previous) && !/echo|&&/.test(previous);
  }
  return false;
}

async function assertGuestConsoleResult(
  consolePage: Page,
  command: string,
  options: { timeoutMs?: number; requireIdleShell?: boolean } = {},
): Promise<void> {
  const expected = consoleExpectation(command);
  const deadline = Date.now() + (options.timeoutMs ?? (expected ? 15_000 : 1_000));
  const commandMarker = command.slice(0, 20);
  let sawCommand = !options.requireIdleShell;
  let recent = '';
  while (Date.now() < deadline) {
    const lines = consoleLines(await readGuestConsoleText(consolePage));
    recent = lines.slice(-12).join('\n');
    if (CONSOLE_FAILURE.test(recent)) {
      throw new Error(`게스트 콘솔 명령 "${command}"이 실패했습니다.\n${recent}`);
    }
    if (recent.includes(commandMarker) || (expected?.test(recent) ?? false)) sawCommand = true;
    const idle = !options.requireIdleShell || idleShellPrompt(lines.at(-1) ?? '');
    const chainFinished = !options.requireIdleShell || chainMarkerPrinted(lines);
    if (sawCommand && idle && chainFinished && (!expected || expected.test(recent))) return;
    await consolePage.waitForTimeout(1_000);
  }
  if (expected || options.requireIdleShell) {
    throw new Error(`게스트 콘솔 명령 "${command}" 결과를 화면에서 확인하지 못했습니다.\n${recent}`);
  }
}

export type GuestLoginOptions = {
  /** login:과 Password:가 보인 뒤에만 입력한다. 글자 간격은 유지한다. */
  waitForPrompts?: boolean;
  /** 로그인 프롬프트가 나타날 때까지 기다리는 상한. 보이면 바로 입력한다. */
  promptTimeoutMs?: number;
};

/** 새 콘솔이 로그인 화면이면 로그인하고, 이미 셸이면 그대로 둔다. */
export async function loginGuestConsoleIfPrompted(
  consolePage: Page,
  username: string | undefined,
  password: string | undefined,
  options: GuestLoginOptions = {},
): Promise<void> {
  const state = await waitForGuestConsoleState(consolePage, 15_000);
  if (state !== 'login' && state !== 'password') return;
  if (!username || !password) {
    throw new Error('게스트 콘솔 로그인에 TEST_GUEST_USERNAME과 TEST_GUEST_PASSWORD가 필요합니다.');
  }
  await loginGuestConsole(consolePage, username, password, options);
}

async function waitForGuestLoginState(
  consolePage: Page,
  accepted: ReadonlyArray<'login' | 'password' | 'shell'>,
  timeoutMs: number,
): Promise<'login' | 'password' | 'shell'> {
  const deadline = Date.now() + timeoutMs;
  let state: 'login' | 'password' | 'shell' | 'unknown' = 'unknown';
  while (Date.now() < deadline) {
    const text = await readGuestConsoleText(consolePage);
    if (CONSOLE_FAILURE.test(text)) {
      throw new Error(`게스트 콘솔 로그인이 실패했습니다.\n${consoleLines(text).slice(-8).join('\n')}`);
    }
    state = guestConsoleState(text);
    if (state !== 'unknown' && accepted.includes(state)) return state;
    await consolePage.waitForTimeout(1_000);
  }
  throw new Error(
    `게스트 콘솔이 ${accepted.join(' 또는 ')} 상태가 ${Math.round(timeoutMs / 1000)}초 안에 되지 않았습니다. 마지막 상태: ${state}`,
  );
}

/** noVNC 콘솔의 로그인 프롬프트에 게스트 계정 정보를 입력한다. */
export async function loginGuestConsole(
  consolePage: Page,
  username: string,
  password: string,
  options: GuestLoginOptions = {},
): Promise<void> {
  await focusGuestConsole(consolePage);
  await consolePage.keyboard.press('Enter');
  if (!options.waitForPrompts) {
    await consolePage.waitForTimeout(3_000);
    await consolePage.keyboard.type(username, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    await consolePage.waitForTimeout(2_000);
    await consolePage.keyboard.type(password, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    await consolePage.waitForTimeout(5_000);
    return;
  }

  const promptTimeoutMs = options.promptTimeoutMs ?? 30_000;
  let state = await waitForGuestLoginState(consolePage, ['login', 'password', 'shell'], promptTimeoutMs);
  if (state === 'shell') return;
  if (state === 'login') {
    await consolePage.keyboard.type(username, { delay: 100 });
    await consolePage.keyboard.press('Enter');
    state = await waitForGuestLoginState(consolePage, ['password'], promptTimeoutMs);
  }
  await consolePage.keyboard.type(password, { delay: 100 });
  await consolePage.keyboard.press('Enter');
  await waitForGuestLoginState(consolePage, ['shell'], promptTimeoutMs);
}

export type GuestConsoleCommandOptions = {
  /** Shift 조합이 아닌 연속 글자를 한 번에 입력해 slowMo 대기를 줄인다. 기본값 false(한 글자씩). */
  fastTyping?: boolean;
  /** 같은 셸에서 && 로 이어서 실행한다. 각 명령은 그대로 실행되고, 화면 확인은 줄이 끝난 뒤 한 번만 한다. */
  chain?: boolean;
};

/** 로그인된 noVNC 콘솔에서 명령을 차례로 실행한다. */
export async function runGuestConsoleCommands(
  consolePage: Page,
  commands: readonly string[],
  extraEnterAfterLastMs?: number,
  options: GuestConsoleCommandOptions = {},
): Promise<void> {
  await focusGuestConsole(consolePage);
  const chained = options.chain === true && commands.length > 1;
  const queue = chained ? [`${commands.join(' && ')} && echo CINDER_OK`] : commands;
  if (!options.fastTyping) {
    const state = await waitForGuestConsoleState(consolePage, 20_000);
    if (state !== 'shell') {
      throw new Error('게스트 셸 프롬프트가 없어 명령을 입력하지 못했습니다.');
    }
  }
  for (let index = 0; index < queue.length; index += 1) {
    const command = queue[index];
    if (options.fastTyping) {
      await typeGuestConsoleCommand(consolePage, command, true);
    } else if (chained) {
      await typeGuestConsoleCommand(consolePage, command);
    } else {
      await typeVisibleConsoleText(consolePage, command);
    }
    await consolePage.keyboard.press('Enter');
    if (extraEnterAfterLastMs !== undefined && index === queue.length - 1) {
      await consolePage.waitForTimeout(extraEnterAfterLastMs);
      await consolePage.keyboard.press('Enter');
    }
    if (chained) {
      await assertGuestConsoleResult(consolePage, command, {
        timeoutMs: 180_000,
        requireIdleShell: true,
      });
      continue;
    }
    await consolePage.waitForTimeout(1_500);
    if (!options.fastTyping) {
      await assertGuestConsoleResult(consolePage, command);
    }
  }
  if (!chained) await consolePage.waitForTimeout(3_000);
}

const SHIFTED_CONSOLE_KEYS: Readonly<Record<string, string>> = {
  '!': 'Shift+Digit1',
  '@': 'Shift+Digit2',
  '#': 'Shift+Digit3',
  '$': 'Shift+Digit4',
  '%': 'Shift+Digit5',
  '^': 'Shift+Digit6',
  '&': 'Shift+Digit7',
  '*': 'Shift+Digit8',
  '(': 'Shift+Digit9',
  ')': 'Shift+Digit0',
  '_': 'Shift+Minus',
  '+': 'Shift+Equal',
  '{': 'Shift+BracketLeft',
  '}': 'Shift+BracketRight',
  '|': 'Shift+Backslash',
  ':': 'Shift+Semicolon',
  '"': 'Shift+Quote',
  '<': 'Shift+Comma',
  '>': 'Shift+Period',
  '?': 'Shift+Slash',
  '~': 'Shift+Backquote',
};

async function typeGuestConsoleCommand(
  consolePage: Page,
  command: string,
  fastTyping = false,
): Promise<void> {
  // fastTyping: slowMo는 키보드 호출마다 적용되므로 연속 글자를 묶어 입력한다. 키 순서는 같다.
  // 그 외에는 일반 문자를 40ms 간격으로 묶어 입력하고, Shift 문자는 개별로 누른다.
  let pending = '';
  const flushPending = async () => {
    if (!pending) return;
    if (fastTyping) {
      await consolePage.keyboard.type(pending);
    } else {
      await consolePage.keyboard.type(pending, { delay: 40 });
    }
    pending = '';
  };
  for (const character of command) {
    const shiftedKey = SHIFTED_CONSOLE_KEYS[character];
    if (!shiftedKey) {
      pending += character;
      continue;
    }
    await flushPending();
    await consolePage.keyboard.press(shiftedKey);
  }
  await flushPending();
}

type ContrabassIdsKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

export type NovaInstanceCreateOptions = {
  role: 'DHCP' | 'STATIC' | 'NONSTOP';
  name: string;
  description: string;
  idsKey: ContrabassIdsKey;
  flavorName: string;
  networkName: string;
  subnetName?: string;
  fixedIp?: string;
  enableSnapshotSchedule?: boolean;
  enableNonstop?: boolean;
  toggleKeypairName?: string;
  verifySecurityGuide?: boolean;
  instanceSnapshotName?: string;
  placementGroupName?: string;
  /** 호스트 지정 시 고를 컴퓨트 호스트. 없으면 기존처럼 "자동 지정"을 유지한다. */
  hostName?: string;
  /** hostName과 함께 고를 가용성 존. 기본값 nova. */
  availabilityZone?: string;  expectFailure?: boolean;
  skipIdsSave?: boolean;
  skipStatusWait?: boolean;
};

function novaFormItem(root: Page | Locator, label: string | RegExp): Locator {
  return root
    .locator('.form-item > .item-label')
    .filter({ hasText: label })
    .first()
    .locator('..');
}

function novaNumberInputByLabel(
  root: Page | Locator,
  label: string | RegExp,
): Locator {
  const formItem = novaFormItem(root, label);
  return formItem
    .getByRole('spinbutton')
    .or(formItem.locator('.ant-input-number-input'))
    .first();
}

async function nextNovaCreateStep(page: Page): Promise<void> {
  const button = page.getByRole('button', { name: '다음', exact: true });
  await expect(button).toBeVisible({ timeout: 15_000 });
  await expect(button).toBeEnabled();
  await button.click();
}

async function setNovaCheckboxByText(
  root: Page | Locator,
  label: string | RegExp,
  checked: boolean,
): Promise<void> {
  const roleCheckbox = root.getByRole('checkbox', { name: label }).first();
  const control = await roleCheckbox.count() > 0
    ? roleCheckbox
    : root.getByLabel(label).first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  if (checked) {
    await control.check();
    await expect(control).toBeChecked();
  } else {
    await control.uncheck();
    await expect(control).not.toBeChecked();
  }
}

async function setNovaSwitchByText(
  page: Page,
  label: string | RegExp,
  enabled: boolean,
): Promise<void> {
  const direct = page.getByRole('switch', { name: label }).first();
  const control = await direct.isVisible().catch(() => false)
    ? direct
    : novaFormItem(page, label).getByRole('switch').first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  const current = await control.getAttribute('aria-checked') === 'true';
  if (current !== enabled) await control.click();
}

async function selectNovaNamedRow(root: Page | Locator, name: string): Promise<void> {
  await selectTableRow(root.locator('tbody tr').filter({ hasText: name }).first());
}

async function clickVisibleDropdownOption(
  dropdown: Locator,
  selector: Locator,
  option: string | RegExp,
): Promise<boolean> {
  const roleOption = dropdown.getByRole('option', { name: option }).first();
  if (await roleOption.isVisible().catch(() => false)) {
    await roleOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }

  const fallbackOption = dropdown
    .locator('.ant-select-item-option')
    .filter({ hasText: option })
    .first();
  if (await fallbackOption.isVisible().catch(() => false)) {
    await fallbackOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }
  return false;
}

/** 볼륨 타입 목록은 연 뒤 맨 위에서 한 줄씩 내려가며 찾는다. */
async function scanDropdownOption(
  selector: Locator,
  option: string | RegExp,
): Promise<void> {
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = selector.page();
  const dropdown = page.locator('.ant-select-dropdown:visible').last();
  await expect(dropdown).toBeVisible({ timeout: 10_000 });
  const holder = dropdown.locator('.rc-virtual-list-holder').first();

  if (await holder.isVisible().catch(() => false)) {
    await holder.evaluate((element: HTMLElement) => {
      element.scrollTop = 0;
      element.dispatchEvent(new Event('scroll'));
    });
    await page.waitForTimeout(400);
  }

  for (let attempt = 0; attempt < 80; attempt += 1) {
    if (await clickVisibleDropdownOption(dropdown, selector, option)) return;

    if (!(await holder.isVisible().catch(() => false))) {
      await page.keyboard.press('ArrowDown');
      await page.waitForTimeout(280);
      continue;
    }

    const reachedEnd = await holder.evaluate((element: HTMLElement) => {
      const maxScroll = Math.max(element.scrollHeight - element.clientHeight, 0);
      if (element.scrollTop >= maxScroll) return true;
      element.scrollTop = Math.min(element.scrollTop + 28, maxScroll);
      element.dispatchEvent(new Event('scroll'));
      return false;
    });
    await page.waitForTimeout(280);
    if (reachedEnd) break;
  }

  throw new Error(`드롭다운 옵션을 찾지 못했습니다: ${String(option)}`);
}

function selectedNovaVolumeTypeName(): string {
  const configuredName = TEST_ENV.volumeTypeName;
  if (!configuredName) return requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  return configuredName
    .replaceAll('*', '')
    .replaceAll('_', '')
    .trim()
    .toLowerCase() === 'default'
    ? 'default'
    : configuredName;
}

async function selectNovaVolumeType(page: Page): Promise<void> {
  const volumeTypeName = selectedNovaVolumeTypeName();
  const volumeType = novaFormItem(page, /볼륨 타입|볼륨 유형/);
  await expect(volumeType).toBeVisible({ timeout: 15_000 });
  const optionPattern = volumeTypeName === 'default'
    ? /^\s*(?:\*{0,2}default\*{0,2}|__DEFAULT__)\s*$/i
    : new RegExp(
      `^\\s*${volumeTypeName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`,
      'i',
    );
  const volumeTypeSelect = volumeType.locator('.ant-select').first();
  if (await volumeTypeSelect.isVisible().catch(() => false)) {
    await scanDropdownOption(volumeTypeSelect, optionPattern);
    return;
  }

  // 3.0.5 호환: 이전 화면은 볼륨 타입을 검색 가능한 테이블로 제공한다.
  const search = volumeType.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(search).toBeVisible({ timeout: 15_000 });
  await search.fill(volumeTypeName);
  await search.press('Enter');
  const typeRow = volumeType.locator('tbody tr').filter({ hasText: optionPattern }).first();
  await expect(typeRow).toBeVisible({ timeout: 20_000 });
  await selectTableRow(typeRow);
}

async function configureNovaImageAndFlavor(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const imageName = selectedImageName();
  const sourceSearch = page.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(sourceSearch).toBeVisible({ timeout: 15_000 });
  await sourceSearch.fill(imageName);
  await sourceSearch.press('Enter');
  await selectNovaNamedRow(page, imageName);

  const volumeSize = novaNumberInputByLabel(page, /볼륨 크기/);
  await expect(volumeSize).toBeVisible({ timeout: 15_000 });
  await volumeSize.fill('12');
  await volumeSize.press('Tab');
  await setNovaCheckboxByText(page, /인스턴스와 일괄 삭제/, true);
  await selectNovaVolumeType(page);

  const flavor = novaFormItem(page, /인스턴스 유형/);
  const flavorSearch = flavor.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(flavorSearch).toBeVisible({ timeout: 15_000 });
  await flavorSearch.fill(options.flavorName);
  await flavorSearch.press('Enter');
  await selectNovaNamedRow(flavor, options.flavorName);

  await setNovaSwitchByText(
    page,
    /무중단 인스턴스 유형 변경 허용/,
    Boolean(options.enableNonstop),
  );
  if (options.enableNonstop) {
    for (const label of [/최대 가상 CPU/, /최대 가상 메모리/]) {
      const input = novaNumberInputByLabel(page, label);
      await expect(input).toBeVisible({ timeout: 10_000 });
      await input.fill('16');
      await input.press('Tab');
      await expect(input).toHaveValue('16');
    }
  }
}

async function configureNovaSnapshotSourceAndFlavor(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const snapshotName = options.instanceSnapshotName;
  if (!snapshotName) {
    throw new Error('인스턴스 스냅샷 기반 생성에는 instanceSnapshotName이 필요합니다.');
  }

  const snapshotSource = page.getByRole('radio', { name: /인스턴스 스냅샷/ }).first();
  if (await snapshotSource.isVisible().catch(() => false)) {
    await expect(snapshotSource).toBeChecked();
  }
  await expect(page.getByText(snapshotName, { exact: false }).first())
    .toBeVisible({ timeout: 15_000 });

  await setNovaSwitchByText(page, /볼륨 생성/, true);
  const volumeSize = novaNumberInputByLabel(page, /볼륨 크기/);
  await expect(volumeSize).toBeVisible({ timeout: 15_000 });
  await volumeSize.fill('12');
  await volumeSize.press('Tab');
  await setNovaCheckboxByText(page, /인스턴스와 일괄 삭제/, true);

  await selectNovaVolumeType(page);

  const flavor = novaFormItem(page, /인스턴스 유형/);
  const flavorSearch = flavor.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(flavorSearch).toBeVisible({ timeout: 15_000 });
  await flavorSearch.fill(options.flavorName);
  await flavorSearch.press('Enter');
  await selectNovaNamedRow(flavor, options.flavorName);

  await setNovaSwitchByText(
    page,
    /무중단 인스턴스 유형 변경 허용/,
    Boolean(options.enableNonstop),
  );
}

async function configureNovaNetwork(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const addIp = page.getByRole('button', { name: /고정 IP 추가/ }).first();
  await expect(addIp).toBeVisible({ timeout: 15_000 });
  await addIp.click();
  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });

  if (!options.subnetName) {
    const automaticAllocation = modal.getByRole('radio', {
      name: /세그먼트 내 자동 할당/,
    }).first();
    await expect(automaticAllocation).toBeVisible({ timeout: 10_000 });
    await automaticAllocation.check();
    await expect(automaticAllocation).toBeChecked();
    const search = modal.getByPlaceholder(/항목 이름|Please enter|입력/).first();
    await search.fill(options.networkName);
    await search.press('Enter');
    await selectNovaNamedRow(modal, options.networkName);
    await modal.getByRole('button', { name: '추가', exact: true }).click();
    await expect(modal).toBeHidden({ timeout: 30_000 });
    return;
  }

  if (!options.fixedIp) {
    throw new Error('서브넷 내 수동 할당에는 fixedIp가 필요합니다.');
  }
  const manualAllocation = modal.getByRole('radio', {
    name: /서브넷 내 수동 할당/,
  }).first();
  await expect(manualAllocation).toBeVisible({ timeout: 10_000 });
  await manualAllocation.check();
  await expect(manualAllocation).toBeChecked();
  const search = modal.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await search.fill(options.networkName);
  await search.press('Enter');
  await selectNovaNamedRow(modal, options.networkName);
  await modal.getByRole('button', { name: '다음', exact: true }).click();
  await selectNovaNamedRow(modal, options.subnetName);
  await modal.getByRole('button', { name: '다음', exact: true }).click();

  const ip = modal.getByLabel(/IP|주소/).first()
    .or(modal.getByPlaceholder(/IP|주소/).first());
  await expect(ip).toBeVisible({ timeout: 10_000 });
  await ip.fill(options.fixedIp);
  await modal.getByRole('button', { name: '추가', exact: true }).click();
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

async function configureNovaSecurity(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<void> {
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const securityGroup = novaFormItem(page, /보안 그룹/);
  const defaultRow = securityGroup.locator('tbody tr')
    .filter({ hasText: /^default/i })
    .first();
  if (await defaultRow.isVisible().catch(() => false)) {
    await setTableRowChecked(defaultRow, false);
  }

  const securityGroupSearch = securityGroup
    .getByPlaceholder(/항목 이름|Please enter|입력/)
    .first();
  await expect(securityGroupSearch).toBeVisible({ timeout: 15_000 });
  await securityGroupSearch.fill(securityGroupName);
  await securityGroupSearch.press('Enter');
  await setTableRowChecked(
    securityGroup.locator('tbody tr').filter({ hasText: securityGroupName }).first(),
    true,
  );

  if (options.verifySecurityGuide) {
    await expect(page.getByText(
      /인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
    ).first()).toBeVisible();
  }

  if (options.toggleKeypairName) {
    const keypair = novaFormItem(page, /키\s*페어|Key\s*Pair/i);
    await expect(keypair).toBeVisible({ timeout: 15_000 });
    const keypairSearch = keypair
      .getByPlaceholder(/항목 이름|Please enter|입력/)
      .first();
    await expect(keypairSearch).toBeVisible({ timeout: 15_000 });
    await keypairSearch.fill(options.toggleKeypairName);
    await keypairSearch.press('Enter');
    const keypairRow = keypair.locator('tbody tr')
      .filter({ hasText: options.toggleKeypairName })
      .first();
    await setTableRowChecked(keypairRow, true);
    await setTableRowChecked(keypairRow, false);
  }
}

async function configureNovaSnapshotSchedule(page: Page): Promise<void> {
  await setNovaSwitchByText(page, /스냅샷 자동 생성|백업 스케줄/, true);
  const target = new Date(Date.now() + 10 * 60_000);
  const timeItem = novaFormItem(page, /시간 선택/);
  const selectors = timeItem.locator('.ant-select');
  await expect(selectors).toHaveCount(2);
  await selectDropdownOption(selectors.nth(0), new RegExp(`^0?${target.getHours()}$`));
  await selectDropdownOption(
    selectors.nth(1),
    new RegExp(`^${String(target.getMinutes()).padStart(2, '0')}$`),
  );
  await selectDropdownOption(
    novaFormItem(page, /스냅샷 생성 횟수/).locator('.ant-select').first(),
    /^7(?:\s*회)?$/,
  );
}

/** Nova TC들이 공유하는 이미지·인스턴스 스냅샷 기반 인스턴스 생성 흐름. */
export async function createNovaInstance(
  page: Page,
  options: NovaInstanceCreateOptions,
): Promise<Locator> {
  if (options.instanceSnapshotName) {
    await openContrabassMenuList(page, CONTRABASS_MENU.instanceSnapshot);
    const snapshotRow = await findTableRow(page, options.instanceSnapshotName);
    await expect(snapshotRow).toBeVisible();
    await openRowAction(page, snapshotRow, /인스턴스 생성|Create Instance/);
  } else {
    await openInstanceListByMenu(page);
    await clickListCreate(page);
  }
  const createSurface = await waitForCreateSurface(page, /인스턴스 생성|Create Instance/);

  const name = createSurface.getByPlaceholder(/이름을 입력해 주세요/).first();
  await expect(name).toBeVisible({ timeout: 15_000 });
  await name.fill(options.name);

  const description = createSurface.getByPlaceholder(/설명/).first();
  await expect(description).toBeVisible({ timeout: 15_000 });
  await description.fill(options.description);
  await expect(description).toHaveValue(options.description);
  if (!options.instanceSnapshotName) {
    await selectNovaNamedRow(page, TEST_ENV.projectName);
  }
  const normal = page.getByRole('radio', { name: /일반/ }).first();
  await expect(normal).toBeVisible({ timeout: 15_000 });
  await normal.check();
  await expect(normal).toBeChecked();
  if (options.placementGroupName) {
    const placement = page.getByRole('radio', { name: /배치 그룹/ }).first();
    await expect(placement).toBeVisible({ timeout: 15_000 });
    await placement.check();
    await expect(placement).toBeChecked();
    await selectNovaNamedRow(page, options.placementGroupName);
  } else {
    const host = page.getByRole('radio', { name: /호스트 지정/ }).first();
    await expect(host).toBeVisible({ timeout: 15_000 });
    await host.check();
    await expect(host).toBeChecked();
    if (options.hostName) {
      // 호스트 선택 상자는 가용성 존을 고른 뒤에야 [가용성 존, 호스트] 두 번째로 나타난다.
      const hostItem = novaFormItem(page, /^호스트 지정$/);
      const exact = (value: string) => new RegExp(`^${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`);
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostItem.locator('.ant-select').first(), exact(options.availabilityZone ?? 'nova'));
      const hostSelect = hostItem.locator('.ant-select').nth(1);
      await expect(hostSelect).toBeVisible({ timeout: 15_000 });
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostSelect, exact(options.hostName));
    }
  }
  await nextNovaCreateStep(page);

  if (options.instanceSnapshotName) {
    await configureNovaSnapshotSourceAndFlavor(page, options);
  } else {
    await configureNovaImageAndFlavor(page, options);
  }
  await nextNovaCreateStep(page);
  await configureNovaNetwork(page, options);
  await nextNovaCreateStep(page);
  await configureNovaSecurity(page, options);
  await nextNovaCreateStep(page);
  const autoPartition = novaFormItem(page, /디스크 파티셔닝/)
    .getByRole('radio', { name: /자동/ })
    .first();
  if (await autoPartition.isVisible().catch(() => false)) {
    await autoPartition.check();
    await expect(autoPartition).toBeChecked();
  }
  await setNovaCheckboxByText(page, /설정 디스크를 붙여서 인스턴스 부팅/, true);
  if (options.enableSnapshotSchedule) await configureNovaSnapshotSchedule(page);

  if (options.expectFailure) {
    await clickCreateSubmitInSurface(page.locator('body'));
    await expect(page.getByText(
      /실패|오류|호스트가 없|배치 정책|anti-?a[f]*inity|생성할 수 없/i,
    ).first()).toBeVisible({ timeout: 45_000 });
    return page.locator('body');
  }

  await submitCreateForm(
    page,
    page.locator('body'),
    (url, method) => method === 'POST' && /\/compute\/servers(?:\?|$)/.test(url),
    `${options.role} 인스턴스 생성`,
  );
  if (!options.skipIdsSave) saveIdsEnv(options.idsKey, options.name);
  if (options.skipStatusWait) {
    return page.locator('tbody tr').filter({ hasText: options.name }).first();
  }
  await waitForInstanceStatus(page, options.name, /ACTIVE|활성/i);
  return findTableRow(page, options.name);
}

/** 현재 보이는 확인 팝업의 확인 버튼을 누르고 닫힘까지 기다린다. */
export async function confirmVisibleModal(
  page: Page,
  buttonName: string | RegExp = /확인|Confirm|OK/,
): Promise<void> {
  const roleDialog = page.getByRole('dialog').last();
  const modal = await roleDialog.isVisible().catch(() => false)
    ? roleDialog
    : page.locator('.ant-modal:visible').last();
  await expect(modal).toBeVisible({ timeout: 15_000 });
  const button = modal.getByRole('button', { name: buttonName }).last();
  await expect(button).toBeVisible({ timeout: 10_000 });
  await expect(button).toBeEnabled();
  await button.click();
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

export async function selectByLabel(
  root: Page | Locator,
  label: RegExp,
  option: string | RegExp,
): Promise<void> {
  const namedSelector = root.getByRole('combobox', { name: label }).first();
  const item = root.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
  const fallbackSelector = item
    .getByRole('combobox')
    .or(item.locator('.ant-select-selector'))
    .first();
  const selector = await namedSelector.isVisible().catch(() => false)
    ? namedSelector
    : fallbackSelector;
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = 'goto' in root ? root : root.page();
  const roleOption = page.getByRole('option', { name: option }).first();
  if (await roleOption.isVisible().catch(() => false)) {
    await roleOption.click();
    return;
  }
  const optionItem = page.locator('.ant-select-dropdown:visible .ant-select-item-option')
    .filter({ hasText: option })
    .first();
  if (await optionItem.isVisible().catch(() => false)) {
    await optionItem.click();
    return;
  }
  const textTarget = typeof option === 'string'
    ? page.locator('.ant-select-dropdown:visible').getByText(option, { exact: true }).first()
    : page.locator('.ant-select-dropdown:visible').getByText(option).first();
  await expect(textTarget).toBeVisible({ timeout: 10_000 });
  await textTarget.click();
}

export async function fillPlaceholder(
  root: Page | Locator,
  placeholder: string | RegExp,
  value: string,
): Promise<void> {
  const input = root.getByPlaceholder(placeholder).first();
  await expect(input).toBeVisible({ timeout: 20_000 });
  await expect(input).toBeEnabled();
  await input.click();
  await input.fill(value);
}

/** 목록 화면의 `+ 생성` / `생성`만 누른다. 모달 제출 버튼과 섞지 않는다. */
export async function clickListCreate(page: Page): Promise<void> {
  const create = page.getByRole('button', { name: /^\+\s*생성$/ }).first()
    .or(page.getByRole('button', { name: /생성|Create/ }).first());
  await expect(create).toBeVisible({ timeout: 15_000 });
  await expect(create).toBeEnabled();
  await create.click();
}

/**
 * 생성 화면은 모달·드로어·본문 페이지일 수 있다.
 * Ant Design 제목은 heading이 아니라 `.ant-modal-title` / `.ant-drawer-title`인 경우가 많다.
 */
export async function waitForCreateSurface(
  page: Page,
  heading: string | RegExp,
): Promise<Locator> {
  const modalTitle = page.locator('.ant-modal:visible .ant-modal-title').filter({ hasText: heading }).first();
  const drawerTitle = page.locator('.ant-drawer:visible .ant-drawer-title').filter({ hasText: heading }).first();
  const headingEl = page.getByRole('heading', { name: heading }).first();
  await expect.poll(async () => (
    await modalTitle.isVisible().catch(() => false)
    || await drawerTitle.isVisible().catch(() => false)
    || await headingEl.isVisible().catch(() => false)
  ), { timeout: 20_000 }).toBe(true);

  const antModalWithTitle = page.locator('.ant-modal:visible').filter({
    has: page.locator('.ant-modal-title').filter({ hasText: heading }),
  }).first();
  if (await antModalWithTitle.isVisible().catch(() => false)) {
    return antModalWithTitle;
  }

  const antDrawerWithTitle = page.locator('.ant-drawer:visible').filter({
    has: page.locator('.ant-drawer-title').filter({ hasText: heading }),
  }).first();
  if (await antDrawerWithTitle.isVisible().catch(() => false)) {
    return antDrawerWithTitle;
  }

  const dialogWithTitle = page.getByRole('dialog').filter({
    has: page.getByRole('heading', { name: heading }),
  }).first();
  if (await dialogWithTitle.isVisible().catch(() => false)) {
    return dialogWithTitle;
  }

  return page.locator('main, .content, #okestro-contrabass').last();
}

async function isAntModalSurface(surface: Locator): Promise<boolean> {
  return surface.evaluate((element) => {
    if (!(element instanceof Element)) return false;
    return Boolean(
      element.closest('.ant-modal')
      || element.classList.contains('ant-modal')
      || element.classList.contains('ant-modal-content')
      || element.classList.contains('ant-modal-body'),
    );
  }).catch(() => false);
}

/** surface 안의 제출 `생성`/`Create`/`확인`만 클릭한다. 목록 `+ 생성`은 제외. */
async function clickCreateSubmitInSurface(surface: Locator): Promise<void> {
  const exactCreate = surface.getByRole('button', { name: '생성', exact: true });
  const exactCreateEn = surface.getByRole('button', { name: 'Create', exact: true });
  const confirm = surface.getByRole('button', { name: '확인', exact: true });

  let button = exactCreate.last();
  if (!(await exactCreate.count()) || !(await exactCreate.last().isVisible().catch(() => false))) {
    if (await exactCreateEn.count() && await exactCreateEn.last().isVisible().catch(() => false)) {
      button = exactCreateEn.last();
    } else {
      button = confirm.last();
    }
  }

  await expect(button).toBeVisible({ timeout: 15_000 });
  await expect(button).toBeEnabled();
  await button.scrollIntoViewIfNeeded().catch(() => undefined);
  const force = await isAntModalSurface(surface);
  await button.click(force ? { force: true } : undefined);
}

/**
 * surface 안에서만 생성 제출을 누르고 API 응답을 검증한다.
 * 페이지 전역 `.first()` / `.last()`로 `생성`을 고르지 않는다.
 */
export async function submitCreateForm(
  page: Page,
  surface: Locator,
  matcher: (url: string, method: string) => boolean,
  label: string,
  timeout = 30_000,
): Promise<Response> {
  const responsePromise = page.waitForResponse(
    response => matcher(response.url(), response.request().method()),
    { timeout },
  );
  const [response] = await Promise.all([responsePromise, clickCreateSubmitInSurface(surface)]);
  const payload = await assertContrabassResponse(response, label);
  debugApi(response.request().method(), response.url(), response.status(), payload);
  return response;
}

export function pageCreateSurface(page: Page): Locator {
  // 전체 페이지형 생성 화면의 제출 버튼은 본문 밖의 고정 footer에 렌더링될 수 있다.
  // 정확한 `생성`/`Create` 버튼만 고르는 submit helper에 body 전체를 전달한다.
  return page.locator('body');
}

export async function openRowAction(
  page: Page,
  row: Locator,
  actionName: string | RegExp,
): Promise<void> {
  const actionCandidates = [
    row.getByRole('button', { name: 'more_horiz', exact: true }).last(),
    row.getByRole('button', { name: /more_horiz|작업|…|\.\.\./ }).last(),
    row.locator('td').last().getByRole('button').last(),
    row.locator('td').last().locator('button').last(),
    row.locator('button').last(),
  ];
  const maxAttempts = 2;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    await page.keyboard.press('Escape').catch(() => undefined);
    await expect(row, '작업을 수행할 행이 화면에 표시되어야 합니다.').toBeVisible();
    await row.scrollIntoViewIfNeeded();
    await row.hover().catch(() => undefined);

    for (const action of actionCandidates) {
      if (!await action.isVisible().catch(() => false)) continue;
      await expect(action).toBeEnabled();
      await action.hover();

      let menu = await visibleRowActionMenu(page, actionName);
      if (!menu) {
        await action.click({ timeout: 5_000 }).catch(() => undefined);
        menu = await visibleRowActionMenu(page, actionName);
      }
      if (!menu) continue;

      try {
        await expect(menu).not.toHaveClass(/ant-slide-.*-(enter|leave)/);
        const item = menu.getByRole('menuitem', { name: actionName })
          .or(menu.locator('.ant-dropdown-menu-item').filter({ hasText: actionName }))
          .last();
        await expect(item).toBeVisible();
        await expect(item).not.toHaveAttribute('aria-disabled', 'true');
        await expect(item).not.toHaveClass(/ant-dropdown-menu-item-disabled/);
        await item.hover({ force: true });
        await item.click({ timeout: 5_000 })
          .catch(() => item.click({ force: true, timeout: 5_000 }));
        return;
      } catch (error) {
        if (page.isClosed()) throw error;
        await page.keyboard.press('Escape').catch(() => undefined);
      }
    }
    if (attempt < maxAttempts) {
      console.warn(`[행 작업] ${String(actionName)} 메뉴 상태가 유실되어 다시 엽니다 (${attempt + 1}/${maxAttempts}).`);
    }
  }
  throw new Error(`${String(actionName)} 행 작업 메뉴를 ${maxAttempts}회 연속 열지 못했습니다.`);
}

async function visibleRowActionMenu(page: Page, actionName: string | RegExp): Promise<Locator | undefined> {
  const item = page.getByRole('menuitem', { name: actionName })
    .or(page.locator('.ant-dropdown-menu-item').filter({ hasText: actionName }));
  const candidates = [
    page.locator('.ant-dropdown').filter({ visible: true }).filter({ has: item }).last(),
    page.locator('.ant-dropdown-menu').filter({ visible: true }).filter({ has: item }).last(),
  ];
  for (const candidate of candidates) {
    if (await candidate.waitFor({ state: 'visible', timeout: 2_000 })
      .then(() => true).catch(() => false)) return candidate;
  }
  return undefined;
}

const SEARCH_INPUT = [
  '.ant-input-search input',
  '.table-search input',
  'input[placeholder*="항목 이름 또는 값을 입력해 주세요"]',
  'input[placeholder*="Please enter"]',
].join(', ');

export type DeleteResourceOptions = {
  confirmationCheckbox?: RegExp;
  responsePath?: string;
  expectedSuccessCount?: number;
  timeout?: number;
  /** 목록 API에서 이름이 사라지면 삭제된 것으로 보고, 이후 화면을 한 번 갱신한다. */
  absenceApiPath?: string;
  /** 화면 행이 사라지면 DELETE 응답을 기다리지 않고 다음으로 넘어간다. */
  continueWhenRowGone?: boolean;
  /** 행이 남아 있으면 이 목록 주소로 다시 들어간다. 새로고침은 대시보드로 이동한다. */
  reentryPath?: string;
};

async function applySearch(page: Page, name: string): Promise<void> {
  const appliedTerms = await page
    .locator('.ant-tag:visible:has(.ant-tag-close-icon) .tag-wrap-text')
    .allInnerTexts();
  if (
    appliedTerms.length > 0
    && appliedTerms.every(term => term.trim() === name)
  ) {
    await waitForContrabassListReady(page);
    return;
  }

  await clearSearch(page);
  const search = page.locator(SEARCH_INPUT).first();
  if (!await search.isVisible().catch(() => false)) return;
  await search.fill(name);
  const searchButton = page.locator('.ant-input-search-button').first()
    .or(page.getByRole('button', { name: '조회', exact: true }).first());
  if (await searchButton.isVisible().catch(() => false)) {
    await searchButton.click();
  } else {
    await search.press('Enter');
  }
  await waitForContrabassListReady(page);
}

/** 목록을 이름으로 검색하고 로딩이 끝난 뒤 행을 찾는다. 없으면 undefined. */
export async function optionalRow(page: Page, name: string): Promise<Locator | undefined> {
  await applySearch(page, name);
  const row = page.locator('tbody tr').filter({ hasText: name }).first();
  return await row.isVisible().catch(() => false) ? row : undefined;
}

/**
 * 현재 목록에 남은 채 행 상태를 기다린다.
 * 새로고침 버튼 또는 현재 왼쪽 메뉴를 사용하고 page.goto는 쓰지 않는다.
 */
export async function waitForListRowStatus(
  page: Page,
  name: string,
  expected: RegExp,
  timeout = 10 * 60_000,
  intervals = [2_000, 5_000, 10_000, 15_000],
): Promise<string> {
  let rowText = '';
  await expect.poll(async () => {
    await refreshContrabassMenuList(page);
    const row = await optionalRow(page, name);
    if (!row) return '';
    rowText = await row.innerText();
    if (/ERROR|FAILED|오류|실패/i.test(rowText)) {
      throw new Error(`${name} entered an error state: ${rowText}`);
    }
    return rowText;
  }, { timeout, intervals }).toMatch(expected);
  return rowText;
}

async function visibleDeleteModal(page: Page): Promise<Locator | undefined> {
  const modal = page.locator('.ant-modal:visible').last();
  return await modal.isVisible().catch(() => false) ? modal : undefined;
}

async function clickFirstEnabled(buttons: Locator): Promise<boolean> {
  for (let index = 0; index < await buttons.count(); index += 1) {
    const button = buttons.nth(index);
    if (await button.isVisible().catch(() => false) && await button.isEnabled().catch(() => false)) {
      await button.click();
      return true;
    }
  }
  return false;
}

async function openDeleteModal(
  page: Page,
  row: Locator,
  resourceName: string,
): Promise<void> {
  // 키페어 등: 행의 '삭제' 열에 trash 아이콘만 있는 경우 (accessible name이 delete 리거처일 수 있음)
  const rowIconDelete = row.getByRole('button', { name: /삭제|해지|해제|delete|Delete|Release/i }).first()
    .or(row.getByText(/^(해지|해제|삭제)$/))
    .or(row.locator('button:has(.anticon-delete), button:has(.anticon-delete-outlined)').first());
  if (await clickFirstEnabled(rowIconDelete)) {
    if (await visibleDeleteModal(page)) return;
  }

  const checkbox = row.locator('input[type="checkbox"]').first();
  const checkboxWrapper = row.locator('.ant-checkbox-wrapper, .ant-checkbox').first();
  if (await checkbox.isVisible().catch(() => false)) {
    if (!await checkbox.isChecked()) await checkbox.check({ force: true });
  } else if (await checkboxWrapper.isVisible().catch(() => false)) {
    if (!await checkboxWrapper.locator('.ant-checkbox-checked, input:checked').count()) {
      await checkboxWrapper.click({ force: true });
    }
  }

  const topDelete = page.getByRole('button', { name: /^(삭제|해지|Delete|Release)$/i });
  if (await clickFirstEnabled(topDelete)) {
    if (await visibleDeleteModal(page)) return;
  }

  const rowActions = row.getByRole('button', { name: /more_horiz|작업/ }).first()
    .or(row.locator('.ant-dropdown-trigger').first())
    .or(row.locator('td').last().locator('button').last());
  if (await rowActions.isVisible().catch(() => false)) {
    await openRowAction(page, row, /^(삭제|해지|Delete|Release)$/i);
    await expect(page.locator('.ant-modal:visible').last()).toBeVisible({ timeout: 10_000 });
    return;
  }

  throw new Error(`[삭제] "${resourceName}" 행에서 삭제 동작 또는 확인 팝업을 찾지 못했습니다.`);
}

async function confirmDelete(
  page: Page,
  resourceName: string,
  options: DeleteResourceOptions,
): Promise<Locator> {
  const modal = page.locator('.ant-modal:visible').last();
  await expect(modal, `[삭제] "${resourceName}" 삭제 확인 팝업`).toBeVisible({ timeout: 10_000 });
  if (options.confirmationCheckbox) {
    const resourceOption = modal
      .locator('.ant-checkbox-wrapper, label')
      .filter({ hasText: options.confirmationCheckbox })
      .first();
    if (await resourceOption.isVisible().catch(() => false)) {
      const input = resourceOption.locator('input[type="checkbox"]').first();
      const isChecked = await input.isChecked().catch(async () => (
        await resourceOption.locator('.ant-checkbox-checked, input:checked').count()
      ) > 0);
      if (!isChecked) await resourceOption.click({ force: true });
      await expect.poll(async () => (
        await input.isChecked().catch(async () => (
          await resourceOption.locator('.ant-checkbox-checked, input:checked').count()
        ) > 0)
      ), { timeout: 5_000 }).toBe(true);
    }
  }
  const acknowledgement = modal.locator('.ant-checkbox-wrapper, label')
    .filter({ hasText: /확인했습니다\.?|동의/ })
    .first();
  if (await acknowledgement.isVisible().catch(() => false)) {
    const input = acknowledgement.locator('input[type="checkbox"]').first();
    if (!await input.isChecked().catch(() => false)) {
      await acknowledgement.click();
    }
    await expect.poll(async () => (
      await input.isChecked().catch(async () => (
        await acknowledgement.locator('.ant-checkbox-checked, input:checked').count()
      ) > 0)
    ), { timeout: 5_000 }).toBe(true);
  }
  const confirm = modal.getByRole('button', { name: /^(삭제|해지|Delete|Release|확인|OK)$/i }).last();
  await expect(confirm).toBeEnabled({ timeout: 10_000 });
  await confirm.click();
  return modal;
}

const DELETE_REQUEST_TIMEOUT_MS = 30_000;
/** 세그먼트 삭제는 목록에서 사라진 뒤에도 응답이 60초 뒤에 온다. */
const DELETE_RESPONSE_TIMEOUT_MS = 90_000;

function clickedDeleteTargets(request: Request): string[] {
  let body: Record<string, unknown> | null;
  try {
    body = request.postDataJSON() as Record<string, unknown> | null;
  } catch {
    return [];
  }
  const values = Object.values(body ?? {}).find(value => (
    Array.isArray(value)
    && value.length > 0
    && value.every(item => typeof item === 'string')
  ));
  return (values as string[] | undefined) ?? [];
}

function isClickedDeleteRequest(request: Request, responsePath?: string): boolean {
  try {
    if (request.method() !== 'DELETE') return false;
    const url = new URL(request.url());
    if (responsePath) return url.pathname === responsePath;
    if (!/\/v1\/contrabass\/(?:api|admin)\//.test(url.pathname)) return false;
    return clickedDeleteTargets(request).length > 0
      || /\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(url.pathname);
  } catch {
    return false;
  }
}

function deleteResponseLabel(request: Request, resourceName: string): string {
  const pathname = new URL(request.url()).pathname;
  const targets = clickedDeleteTargets(request);
  const targetText = targets.length ? ` ${targets.join(', ')}` : '';
  return `[삭제] ${resourceName} (${pathname}${targetText})`;
}

async function responseOfDeleteRequest(request: Request): Promise<Response> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const pending = request.response().catch(() => null);
  try {
    const response = await Promise.race([
      pending,
      new Promise<null>((_, reject) => {
        timer = setTimeout(() => {
          reject(new Error(
            `삭제 응답이 ${DELETE_RESPONSE_TIMEOUT_MS / 1000}초 안에 도착하지 않았습니다.`,
          ));
        }, DELETE_RESPONSE_TIMEOUT_MS);
      }),
    ]);
    if (!response) {
      throw new Error(
        `삭제 요청이 응답 없이 실패했습니다: ${request.failure()?.errorText ?? '알 수 없는 네트워크 오류'}`,
      );
    }
    return response;
  } finally {
    if (timer) clearTimeout(timer);
  }
}

/**
 * 확인 클릭 이후에 새로 나간 DELETE 요청의 응답만 반환한다.
 * 이전 단계에 남아 있던 늦은 응답은 이 단계의 결과로 쓰지 않는다.
 */
async function clickedDeleteRequest(
  page: Page,
  click: () => Promise<unknown>,
  responsePath?: string,
): Promise<Request | undefined> {
  const requestPromise = page.waitForRequest(
    request => isClickedDeleteRequest(request, responsePath),
    { timeout: DELETE_REQUEST_TIMEOUT_MS },
  ).catch(error => {
    if (responsePath) throw error;
    return undefined;
  });
  const [, request] = await Promise.all([click(), requestPromise]);
  return request;
}

export async function waitForClickedDelete(
  page: Page,
  click: () => Promise<unknown>,
  responsePath?: string,
): Promise<Response | undefined> {
  const request = await clickedDeleteRequest(page, click, responsePath);
  if (!request) return undefined;
  return responseOfDeleteRequest(request);
}

async function rowIsGone(row: Locator, timeout: number): Promise<boolean> {
  try {
    await expect(row).toHaveCount(0, { timeout });
    return true;
  } catch {
    return false;
  }
}

/** 응답이 이미 도착한 400만 목록으로 확인한다. 아직 없으면 기다리지 않는다. */
async function noteArrivedDeleteResponse(
  page: Page,
  request: Request | undefined,
  resourceName: string,
): Promise<void> {
  if (!request) return;
  const pending = request.response().catch(() => null);
  const response = await Promise.race([
    pending,
    new Promise<null>(resolve => setTimeout(() => resolve(null), 0)),
  ]);
  if (!response || response.ok()) return;
  const stillPresent = await deleteTargetsRemain(page, response.request()).catch(() => undefined);
  if (stillPresent === false) {
    const body = (await response.text().catch(() => '')).slice(0, 500);
    const sent = response.request();
    console.warn(
      `[삭제] "${resourceName}" 자원은 삭제됐으나 ${sent.method()} ${sent.url()} 가 ${response.status()}을 반환했습니다. ${body}`,
    );
    return;
  }
  await assertContrabassResponse(response, deleteResponseLabel(response.request(), resourceName));
}

function listedResourceRow(page: Page, resourceName: string): Locator {
  return page.locator('main tbody tr').filter({ hasText: resourceName });
}

async function finishWhenRowGone(
  page: Page,
  modal: Locator,
  request: Request | undefined,
  resourceName: string,
  reentryPath?: string,
): Promise<void> {
  const row = listedResourceRow(page, resourceName);
  const released = async () => {
    await noteArrivedDeleteResponse(page, request, resourceName);
    await expect(modal).toBeHidden({ timeout: 2_000 }).catch(() => undefined);
  };
  if (await rowIsGone(row, 5_000)) {
    await released();
    return;
  }
  if (reentryPath) {
    await openContrabassList(page, reentryPath);
    if (await rowIsGone(row, 5_000)) {
      await released();
      return;
    }
  }
  await noteArrivedDeleteResponse(page, request, resourceName);
  throw new Error(`"${resourceName}" 삭제 후 화면 목록에서 행이 사라지지 않았습니다`);
}

async function deleteRow(
  page: Page,
  row: Locator,
  resourceName: string,
  options: DeleteResourceOptions,
): Promise<void> {
  await openDeleteModal(page, row, resourceName);
  let modal: Locator | undefined;
  const request = await clickedDeleteRequest(page, async () => {
    modal = await confirmDelete(page, resourceName, options);
  }, options.responsePath);
  if (!modal) {
    throw new Error(`[삭제] "${resourceName}" 삭제 확인을 끝내지 못했습니다.`);
  }
  if (options.continueWhenRowGone) {
    await finishWhenRowGone(page, modal, request, resourceName, options.reentryPath);
    return;
  }
  const response = request ? await responseOfDeleteRequest(request) : undefined;
  if (response && !response.ok()) {
    const stillPresent = await deleteTargetsRemain(page, response.request()).catch(() => undefined);
    if (stillPresent === false) {
      const body = (await response.text().catch(() => '')).slice(0, 500);
      const request = response.request();
      console.warn(
        `[삭제] "${resourceName}" 자원은 삭제됐으나 ${request.method()} ${request.url()} 가 ${response.status()}을 반환했습니다. ${body}`,
      );
    } else {
      await assertContrabassResponse(
        response,
        deleteResponseLabel(response.request(), resourceName),
      );
    }
  } else if (response) {
    const payload = await assertContrabassResponse(
      response,
      deleteResponseLabel(response.request(), resourceName),
    );
    if (options.expectedSuccessCount !== undefined) {
      const requestBody = response.request().postDataJSON() as Record<string, unknown> | null;
      const requestedIds = Object.entries(requestBody ?? {})
        .find(([key, value]) => /Ids$/i.test(key) && Array.isArray(value))?.[1] as unknown[] | undefined;
      if (requestedIds?.length !== options.expectedSuccessCount) {
        throw new Error(
          `[삭제] ${resourceName} API 요청 건수 오류: `
          + `예상 ${options.expectedSuccessCount}건, 실제 ${requestedIds?.length ?? '확인 불가'}건`,
        );
      }
      const result = payload.data as { successCount?: number; failedCount?: number } | undefined;
      if (result?.successCount !== options.expectedSuccessCount || result?.failedCount !== 0) {
        throw new Error(`[삭제] ${resourceName} API 처리 건수 오류: ${JSON.stringify(payload.data)}`);
      }
    }
  }
  await expect(modal).toBeHidden({ timeout: 30_000 });
}

const DELETE_LIST_HEADER_NAMES = [
  'accept',
  'accept-language',
  'authorization',
  'x-project-id',
  'x-project-name',
  'x-provider-id',
  'x-provider-name',
] as const;

function isNamedListGet(request: Request, apiPath: string): boolean {
  try {
    return request.method() === 'GET' && new URL(request.url()).pathname === apiPath;
  } catch {
    return false;
  }
}

function namedListHeaders(request: Request): Record<string, string> {
  const source = request.headers();
  const headers: Record<string, string> = {};
  for (const name of DELETE_LIST_HEADER_NAMES) {
    if (source[name]) headers[name] = source[name];
  }
  return headers;
}

async function authorizationFromCookie(page: Page): Promise<string | undefined> {
  const accessToken = (await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value;
  return accessToken ? `Bearer ${accessToken}` : undefined;
}

async function captureDeleteListHeaders(
  page: Page,
  apiPath: string,
  openList: () => Promise<void>,
): Promise<Record<string, string>> {
  const requestPromise = page.waitForRequest(
    request => isNamedListGet(request, apiPath),
    { timeout: 60_000 },
  ).catch(() => undefined);
  await openList();
  let request = await requestPromise;
  if (!request) {
    const refreshRequest = page.waitForRequest(
      candidate => isNamedListGet(candidate, apiPath),
      { timeout: 60_000 },
    ).catch(() => undefined);
    if (await clickListRefresh(page)) request = await refreshRequest;
  }
  const headers = request ? namedListHeaders(request) : {};
  if (!headers.authorization) {
    const authorization = await authorizationFromCookie(page);
    if (authorization) headers.authorization = authorization;
  }
  if (!headers.authorization) {
    throw new Error(`${apiPath} 삭제 확인에 필요한 인증 헤더를 확인하지 못했습니다.`);
  }
  return headers;
}

async function currentDeleteListHeaders(
  page: Page,
  baseHeaders: Record<string, string>,
): Promise<Record<string, string>> {
  const headers = { ...baseHeaders };
  const authorization = await authorizationFromCookie(page);
  if (authorization) headers.authorization = authorization;
  return headers;
}

async function namedListRecords(
  response: APIResponse,
): Promise<Array<{ id?: string; name?: string; status?: string }>> {
  if (response.status() === 401 || response.status() === 403) {
    throw new Error('[Auth] 삭제 확인 중 Contrabass 인증 세션이 만료되었습니다.');
  }
  if (response.status() === 429 || response.status() >= 500) {
    throw new Error(`목록 API가 일시적으로 응답하지 않습니다. HTTP ${response.status()}`);
  }
  if (!response.ok()) {
    throw new Error(`목록 API 요청이 실패했습니다. HTTP ${response.status()}`);
  }
  const payload = await response.json() as Record<string, unknown>;
  if (!isSuccessfulReturnCode(payload.returnCode)) {
    throw new Error(`목록 API returnCode가 실패입니다: ${JSON.stringify(payload.returnCode)}`);
  }
  if (!Array.isArray(payload.data)) {
    throw new Error('목록 API 응답에 data 배열이 없습니다.');
  }
  return payload.data.flatMap(item => {
    if (!item || typeof item !== 'object' || Array.isArray(item)) return [];
    const record = item as Record<string, unknown>;
    return [{
      id: typeof record.id === 'string' ? record.id : undefined,
      name: typeof record.name === 'string' ? record.name : undefined,
      status: typeof record.status === 'string' ? record.status : undefined,
    }];
  });
}

/** 삭제 응답이 실패여도 목록에 대상이 없으면 삭제는 된 것이다. 목록은 한 번만 조회한다. */
async function deleteTargetsRemain(page: Page, request: Request): Promise<boolean> {
  const targets = clickedDeleteTargets(request);
  if (targets.length === 0) {
    throw new Error('삭제 요청에서 대상 ID를 확인하지 못했습니다.');
  }
  const headers = namedListHeaders(request);
  if (!headers.authorization) {
    const authorization = await authorizationFromCookie(page);
    if (authorization) headers.authorization = authorization;
  }
  if (!headers.authorization) {
    throw new Error('삭제 결과 확인에 필요한 인증 헤더를 확인하지 못했습니다.');
  }
  const endpoint = new URL(request.url());
  endpoint.search = '';
  endpoint.searchParams.set('size', '2000');
  endpoint.searchParams.set('page', '0');
  const response = await page.request.get(endpoint.toString(), {
    headers,
    timeout: 30_000,
  });
  const records = await namedListRecords(response);
  const wanted = new Set(targets);
  return records.some(record => (
    (record.id !== undefined && wanted.has(record.id))
    || (record.name !== undefined && wanted.has(record.name))
  ));
}

/** 화면 행이 바로 빠지면 끝난다. 남아 있을 때만 한 번 새로고침하고 다시 확인한다. */
async function expectUiRowGone(
  row: Locator,
  message: string,
  refresh: () => Promise<void>,
  timeoutAfterRefresh: number,
): Promise<void> {
  try {
    await expect(row).toHaveCount(0, { timeout: 5_000 });
    return;
  } catch {
    await refresh();
  }
  try {
    await expect(row).toHaveCount(0, { timeout: timeoutAfterRefresh });
  } catch {
    throw new Error(message);
  }
}

async function readNamedListRecord(
  page: Page,
  baseHeaders: Record<string, string>,
  apiPath: string,
  name: string,
): Promise<{ id?: string; name?: string; status?: string } | undefined> {
  const endpoint = new URL(apiPath, page.url());
  endpoint.searchParams.set('size', '2000');
  endpoint.searchParams.set('page', '0');
  let response: APIResponse;
  try {
    response = await page.request.get(endpoint.toString(), {
      headers: await currentDeleteListHeaders(page, baseHeaders),
      timeout: 30_000,
    });
  } catch (error) {
    throw new Error('목록 API 네트워크 요청이 실패했습니다.', { cause: error });
  }
  return (await namedListRecords(response)).find(item => item.name === name);
}

/** 목록 API에 이름이 없을 때까지 확인한다. 조회가 실패하면 그 오류를 그대로 올린다. */
async function assertAbsentFromListApi(
  page: Page,
  baseHeaders: Record<string, string>,
  apiPath: string,
  name: string,
  timeout: number,
): Promise<void> {
  const deadline = Date.now() + timeout;
  const intervals = [500, 1_000, 2_000, 5_000];
  let lastStatus = 'unknown';
  for (let attempt = 0; Date.now() < deadline; attempt += 1) {
    const record = await readNamedListRecord(page, baseHeaders, apiPath, name);
    if (!record) return;
    lastStatus = record.status?.trim().toLocaleLowerCase() || 'unknown';
    if (/error|failed/.test(lastStatus)) {
      throw new Error(`"${name}" 삭제 상태가 ${lastStatus}로 종료되었습니다.`);
    }
    const delay = intervals[Math.min(attempt, intervals.length - 1)];
    const remaining = deadline - Date.now();
    if (remaining <= 0) break;
    await new Promise(resolve => setTimeout(resolve, Math.min(delay, remaining)));
  }
  throw new Error(`"${name}"가 목록 API에서 사라지지 않았습니다. 마지막 상태: ${lastStatus}`);
}

/** API에서 삭제된 뒤 화면 행이 남아 있으면 실패로 보지 않고 경고만 남긴다. */
async function warnIfUiRowRemains(
  row: Locator,
  name: string,
  refresh: () => Promise<void>,
): Promise<void> {
  try {
    await expect(row).toHaveCount(0, { timeout: 5_000 });
    return;
  } catch {
    await refresh().catch(() => undefined);
  }
  if (await row.count().catch(() => 0) > 0) {
    console.warn(`[삭제] "${name}"는 목록 API에서 삭제됐지만 화면에 남아 있습니다.`);
  }
}

export async function deleteListResource(
  page: Page,
  path: string,
  name: string,
  options: DeleteResourceOptions = {},
): Promise<void> {
  const menu = contrabassMenuForPath(path);
  const openList = async () => {
    await openContrabassMenuList(page, menu);
  };
  const refreshOrOpenList = async () => {
    const pathname = new URL(page.url()).pathname;
    if (isContrabassListPath(pathname, menu.pathPrefix)) {
      await refreshContrabassMenuList(page);
      return;
    }
    await openList();
  };

  const absenceHeaders = options.absenceApiPath
    ? await captureDeleteListHeaders(page, options.absenceApiPath, openList)
    : undefined;
  if (!options.absenceApiPath) await openList();
  const row = await optionalRow(page, name);
  if (!row) {
    return;
  }
  const deleteOptions: DeleteResourceOptions = options.absenceApiPath
    ? {
      ...options,
      responsePath: options.responsePath ?? options.absenceApiPath,
      expectedSuccessCount: options.expectedSuccessCount ?? 1,
    }
    : options;
  await deleteRow(page, row, name, {
    ...deleteOptions,
    reentryPath: options.continueWhenRowGone ? menu.pathPrefix : undefined,
  });

  const uiRow = page.locator('tbody tr').filter({ hasText: name });
  const refreshListOnce = async () => {
    if (await clickListRefresh(page)) return;
    await refreshOrOpenList();
  };
  if (options.absenceApiPath && absenceHeaders) {
    await assertAbsentFromListApi(
      page,
      absenceHeaders,
      options.absenceApiPath,
      name,
      options.timeout ?? 5 * 60_000,
    );
    await warnIfUiRowRemains(uiRow, name, refreshListOnce);
    return;
  }
  if (options.continueWhenRowGone) return;

  await expectUiRowGone(
    uiRow,
    `"${name}" 삭제 후 화면 목록에서 행이 사라지지 않았습니다`,
    refreshListOnce,
    options.timeout ?? 5 * 60_000,
  );
}

async function openParentDetailTab(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
  forceReopen = false,
): Promise<Locator | undefined> {
  const menu = contrabassMenuForPath(listPath);
  const pathname = new URL(page.url()).pathname;
  const tab = page.getByRole('tab', { name: tabName }).first();
  const parentVisible = await page.getByText(parentName, { exact: true }).first()
    .isVisible()
    .catch(() => false);
  const openTab = async () => {
    const panel = await selectDetailTab(page, tab, tabName);
    await waitForContrabassListReady(page);
    return panel;
  };

  if (
    !forceReopen
    && isContrabassDetailPath(pathname, menu.pathPrefix)
    && parentVisible
    && await tab.isVisible().catch(() => false)
  ) {
    return openTab();
  }

  await openContrabassMenuList(page, menu);
  const parentRow = await optionalRow(page, parentName);
  if (!parentRow) return undefined;
  const detailLink = parentRow.getByRole('link', { name: parentName, exact: true }).first();
  if (await detailLink.isVisible().catch(() => false)) await detailLink.click();
  else await parentRow.getByText(parentName, { exact: true }).first().click();
  await expect(tab).toBeVisible({ timeout: 15_000 });
  return openTab();
}

const ROUTER_IP_TAB = /IP 대역|IP Range|인터페이스|Interface/;
const ROUTER_HA_PORT = /^HA\s*port\b/i;
const ROUTER_HA_SUBNET = /^HA\s*subnet\b/i;

async function clearSearch(page: Page): Promise<void> {
  const chipClose = page.locator(
    '.ant-tag .anticon-close, .ant-tag-close-icon, .ant-select-selection-item-remove, [class*="search-tag"] button',
  );
  for (let index = 0; index < 10 && await chipClose.count(); index += 1) {
    const close = chipClose.first();
    if (!await close.isVisible().catch(() => false)) break;
    await close.click();
  }
  const search = page.locator(SEARCH_INPUT).first();
  if (await search.isVisible().catch(() => false) && (await search.inputValue().catch(() => ''))) {
    await search.fill('');
    const searchButton = page.locator('.ant-input-search-button').first()
      .or(page.getByRole('button', { name: '조회', exact: true }).first());
    if (await searchButton.isVisible().catch(() => false)) await searchButton.click();
    else await search.press('Enter');
  }
  await waitForContrabassListReady(page);
}

async function openRouterIpRangeTab(
  page: Page,
  routerName: string,
  forceReopen = false,
): Promise<boolean> {
  if (!await openParentDetailTab(
    page,
    CONTRABASS_MENU.router.pathPrefix,
    routerName,
    ROUTER_IP_TAB,
    forceReopen,
  )) {
    return false;
  }
  await clearSearch(page);
  await expect(page.getByRole('button', { name: /IP 대역 추가|Add IP/ }).first()).toBeVisible({ timeout: 15_000 });
  await expect.poll(async () => {
    const text = await routerIpRangePanel(page).innerText().catch(() => '');
    return /HA\s*subnet|gw-snet-/i.test(text);
  }, { timeout: 20_000 }).toBe(true);
  return true;
}

function routerIpRangePanel(page: Page): Locator {
  return page.getByRole('tabpanel', { name: /IP 대역|IP Range/ }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').filter({
      has: page.getByRole('button', { name: /IP 대역 추가|Add IP/ }),
    }));
}

function routerIpRangeRows(page: Page): Locator {
  return routerIpRangePanel(page).locator('tbody tr:not(.ant-table-placeholder)');
}

/** 라우터 상세의 IP 대역 탭에서 기대한 서브넷과 인터페이스 IP 연결을 확인한다. */
export async function verifyRouterIpRangeConnections(
  page: Page,
  routerName: string,
  connections: readonly { subnetName: string; ipAddress: string }[],
): Promise<void> {
  if (!await openRouterIpRangeTab(page, routerName)) {
    throw new Error(`라우터 "${routerName}"의 IP 대역 탭을 열지 못했습니다.`);
  }

  const rows = routerIpRangeRows(page);
  for (const connection of connections) {
    const row = rows.filter({ hasText: connection.subnetName }).first();
    await expect(row).toBeVisible({ timeout: 20_000 });
    await expect(row).toContainText(connection.ipAddress);
  }
}

function routerNonHaInterfaceRows(page: Page): Locator {
  return routerIpRangeRows(page)
    .filter({ hasNotText: /HA\s*port/i })
    .filter({ hasNotText: /HA\s*subnet/i });
}

async function routerIpRangeCellTexts(row: Locator): Promise<string[]> {
  const cells = row.locator('td');
  const texts: string[] = [];
  for (let index = 0; index < await cells.count(); index += 1) {
    const text = (await cells.nth(index).innerText()).trim().split('\n')[0]?.trim() ?? '';
    if (text) texts.push(text);
  }
  return texts;
}

async function routerIpRangeSubnet(row: Locator): Promise<string | undefined> {
  return (await routerIpRangeCellTexts(row)).find(text => (
    ROUTER_HA_SUBNET.test(text) || /snet-/i.test(text)
  ));
}

async function isRouterHaInterfaceRow(row: Locator): Promise<boolean> {
  const cells = await routerIpRangeCellTexts(row);
  return cells.some(text => ROUTER_HA_PORT.test(text) || ROUTER_HA_SUBNET.test(text));
}

async function findDetachableRouterInterface(page: Page): Promise<{ row: Locator; subnetName: string } | undefined> {
  const rows = routerNonHaInterfaceRows(page);
  for (let index = 0; index < await rows.count(); index += 1) {
    const row = rows.nth(index);
    if (!await row.isVisible().catch(() => false)) continue;
    if (await isRouterHaInterfaceRow(row)) continue;
    const subnetName = await routerIpRangeSubnet(row);
    if (!subnetName || ROUTER_HA_SUBNET.test(subnetName)) continue;
    return { row, subnetName };
  }
}

async function routerIpRangeRowSummary(page: Page): Promise<string> {
  const rows = routerIpRangeRows(page);
  const labels: string[] = [];
  for (let index = 0; index < await rows.count(); index += 1) {
    const subnet = await routerIpRangeSubnet(rows.nth(index));
    if (subnet) labels.push(subnet);
  }
  return labels.join(', ') || '(서브넷 없음)';
}

/** 라우터 IP 대역 탭을 연 채로 비HA 서브넷을 차례로 해제한다. */
export async function detachRouterNonHaInterfaces(page: Page, routerName: string): Promise<void> {
  if (!await openRouterIpRangeTab(page, routerName)) return;
  for (let attempt = 0; attempt < 20; attempt += 1) {
    const target = await findDetachableRouterInterface(page);
    if (!target) {
      const summary = await routerIpRangeRowSummary(page);
      if (/gw-snet-/i.test(summary)) {
        throw new Error(`[삭제] 라우터 "${routerName}"에 비HA 서브넷이 남아 있는데 해제하지 못했습니다: ${summary}`);
      }
      if (summary === '(서브넷 없음)') {
        throw new Error(`[삭제] 라우터 "${routerName}" IP 대역 탭에서 서브넷을 읽지 못했습니다.`);
      }
      return;
    }

    await deleteRow(page, target.row, target.subnetName, { continueWhenRowGone: true });
  }
  throw new Error(`[삭제] 라우터 "${routerName}" 비HA IP 대역 해제가 끝나지 않았습니다.`);
}

export async function deleteDetailTabResource(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
  resourceName: string,
): Promise<void> {
  const panel = await openParentDetailTab(page, listPath, parentName, tabName);
  if (!panel) return;
  await applySearch(page, resourceName);
  const row = panel.getByRole('row', { name: resourceName });
  if (await row.count() === 0) return;
  await deleteRow(page, row.first(), resourceName, {});

  const message = `"${resourceName}" 삭제 후 화면에서 행이 사라지지 않았습니다`;
  await expectUiRowGone(
    row,
    message,
    async () => {
      await selectDetailTab(page, page.getByRole('tab', { name: tabName }).first(), tabName);
      if (await clickListRefresh(page)) return;
      if (!await openParentDetailTab(page, listPath, parentName, tabName, true)) {
        throw new Error(message);
      }
    },
    5 * 60_000,
  );
}

export type SubnetConfiguration = {
  cidr: string;
  gatewayIp: string;
  dhcpEnabled: boolean;
  allocationPool?: { start: string; end: string };
  dnsNameservers?: string[];
};

export type NetworkPortConfiguration = {
  networkName: string;
  subnetName: string;
  portName: string;
  description: string;
  securityGroupName?: string;
  /** DHCP가 꺼진 STATIC 서브넷은 기획서 CONT-05_01_14의 '사용자 지정' + 고정 IP가 필요하다. */
  fixedIp?: string;
};

async function setCheckbox(
  page: Page,
  value: string,
  targetChecked: boolean,
): Promise<void> {
  const checkbox = page.locator(`input[type="checkbox"][value="${value}"]`);
  if ((await checkbox.isChecked().catch(() => false)) !== targetChecked) {
    await checkbox.click({ force: true });
  }
}

export async function createInternalNetwork(
  page: Page,
  networkName: string,
): Promise<void> {
  await openContrabassMenuList(page, CONTRABASS_MENU.segment);
  await clickListCreate(page);
  await waitForContrabassReady(page);
  const projectRadio = page.locator('input[type="radio"][value="project"]');
  await expect(projectRadio).toBeVisible({ timeout: 20_000 });
  await projectRadio.check();
  await expect(projectRadio).toBeChecked();

  await page.locator('#name').fill(networkName);
  const mtuInput = page.locator('#mtu');
  if (await mtuInput.count()) await mtuInput.fill('1450');
  await setCheckbox(page, 'shared', true);
  await setCheckbox(page, 'routerExternal', false);
  await setCheckbox(page, 'portSecurityEnabled', true);
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/networks(?:\?|$)/.test(url),
    `세그먼트 ${networkName} 생성`,
  );

  await page.waitForURL(url => isContrabassListPath(url.pathname, CONTRABASS_MENU.segment.pathPrefix), {
    timeout: 25_000,
  });
  await waitForContrabassListReady(page);
  await findTableRow(page, networkName);
}

async function setToggle(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  enabled: boolean,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item, .ant-row').filter({ hasText: label }).first();
  await expect(item).toBeVisible({ timeout: 10_000 });
  const switchControl = item.getByRole('switch').first();
  const control = (await switchControl.count()) > 0
    ? switchControl
    : item.locator('input[type="checkbox"]').first();
  await expect(control).toBeVisible({ timeout: 10_000 });
  const checked = (await control.getAttribute('aria-checked')) === 'true'
    || await control.isChecked().catch(() => false);
  if (checked !== enabled) await control.click();
}

async function fillFormValue(
  form: ReturnType<Page['locator']>,
  label: RegExp,
  value: string,
): Promise<void> {
  const item = form.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
  const input = item.locator('input').first();
  await expect(input).toBeVisible({ timeout: 10_000 });
  await input.fill(value);
}

function isNetworkDetailPath(pathname: string): boolean {
  return /\/contrabass\/network\/network\/[^/]+\/?$/.test(pathname);
}

async function openNetworkDetail(page: Page, networkName: string): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (isNetworkDetailPath(pathname)) {
    const heading = page.getByRole('heading', { name: networkName, exact: true }).first()
      .or(page.getByText(networkName, { exact: true }).first());
    if (await heading.isVisible().catch(() => false)) {
      return;
    }
  }

  await openContrabassMenuList(page, CONTRABASS_MENU.segment);
  const networkRow = await findTableRow(page, networkName);
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/network\/[^/?]+(?:\?.*)?$/),
    networkRow.getByRole('link', { name: networkName, exact: true }).click(),
  ]);
}

async function selectDetailTab(
  page: Page,
  tab: Locator,
  panelName: RegExp,
): Promise<Locator> {
  await expect(tab).toBeVisible({ timeout: 10_000 });

  const panel = page.getByRole('tabpanel', { name: panelName }).first();
  const label = panelName.source.split('|')[0];
  await expect.poll(async () => {
    const selected = await tab.getAttribute('aria-selected') === 'true';
    const open = await panel.isVisible().catch(() => false);
    if (selected && open) return true;
    await tab.click();
    return false;
  }, {
    timeout: 15_000,
    intervals: [200, 500, 1_000],
    message: `${label} 탭이 선택되지 않았습니다`,
  }).toBe(true);
  return panel;
}

export async function createSubnet(
  page: Page,
  networkName: string,
  subnetName: string,
  configuration: SubnetConfiguration,
): Promise<void> {
  await openNetworkDetail(page, networkName);

  const subnetTab = page.getByRole('tab', { name: /서브넷|Subnet/, exact: true });
  const subnetPanel = await selectDetailTab(page, subnetTab, /서브넷|Subnet/);
  const createButton = subnetPanel.getByRole('button', { name: /생성|Create|Add/ }).first();
  await expect(createButton).toBeEnabled();
  await createButton.click();

  const form = await waitForCreateSurface(page, /서브넷 생성|Create Subnet/);
  const nameInput = form.locator('#name, #subnetName, input[placeholder*="서브넷"], input[placeholder*="이름"]').first();
  await expect(nameInput).toBeVisible({ timeout: 10_000 });
  await nameInput.fill(subnetName);
  const cidrInput = form.locator('#cidr, input[placeholder*="CIDR"], input[placeholder*="192."], input[placeholder*="172."]').first();
  await expect(cidrInput).toBeVisible({ timeout: 10_000 });
  await cidrInput.fill(configuration.cidr);
  await setToggle(form, /게이트웨이/, true);
  await fillFormValue(form, /게이트웨이 IP|Gateway IP/, configuration.gatewayIp);
  await setToggle(form, /DHCP/, configuration.dhcpEnabled);

  if (configuration.dhcpEnabled) {
    if (!configuration.allocationPool || !configuration.dnsNameservers?.length) {
      throw new Error(`DHCP 서브넷 ${subnetName}에 할당 풀과 DNS 설정이 필요합니다.`);
    }
    const allocationPool = form.locator('.ant-form-item, .form-item').filter({ hasText: /할당 풀|Allocation Pool/ }).first();
    await expect(allocationPool).toBeVisible({ timeout: 10_000 });
    const poolInput = form.getByPlaceholder('IP, IP 형식을 입력해 주세요.', { exact: true });
    await expect(poolInput).toBeVisible({ timeout: 10_000 });
    await poolInput.fill(`${configuration.allocationPool.start},${configuration.allocationPool.end}`);

    const dns = form.locator('.ant-form-item, .form-item').filter({ hasText: /DNS/ }).first();
    await expect(dns).toBeVisible({ timeout: 10_000 });
    const dnsInput = form.getByPlaceholder('DNS를 입력해 주세요.', { exact: true });
    await expect(dnsInput).toBeVisible({ timeout: 10_000 });
    await dnsInput.fill(configuration.dnsNameservers[0]);
  }
  const subnetResponsePromise = page.waitForResponse(response => response.request().method() === 'POST'
    && /\/network\/subnets(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  // 서브넷 생성은 모달이 아닌 페이지 하단 고정 버튼으로 제출된다.
  // DNS 입력 포커스를 해제한 뒤 버튼이 실제로 동작 가능한 위치에 있는지 확인한다.
  await page.keyboard.press('Tab');
  await clickCreateSubmitInSurface(form);
  await assertContrabassResponse(await subnetResponsePromise, `서브넷 ${subnetName} 생성`);
  // 생성 완료 후 상세 화면은 기본 탭으로 복귀하므로 서브넷 탭을 다시 연다.
  const updatedSubnetPanel = page.getByRole('tabpanel', { name: /서브넷|Subnet/ });
  const subnetRow = updatedSubnetPanel.locator('tbody tr').filter({ hasText: subnetName });
  await expect.poll(async () => {
    if (await subnetTab.getAttribute('aria-selected') !== 'true') {
      await subnetTab.click();
    }
    return subnetRow.count();
  }, { timeout: 20_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}

function isRouterDetailPath(pathname: string): boolean {
  return /\/contrabass\/network\/router\/[^/]+\/?$/.test(pathname);
}

async function openRouterDetail(page: Page, routerName: string): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (isRouterDetailPath(pathname)) {
    const heading = page.getByRole('heading', { name: routerName, exact: true }).first()
      .or(page.getByText(routerName, { exact: true }).first());
    if (await heading.isVisible().catch(() => false)) {
      return;
    }
  }

  await openContrabassMenuList(page, CONTRABASS_MENU.router);
  const routerRow = await findTableRow(page, routerName);
  await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/),
    routerRow.getByRole('link', { name: routerName, exact: true }).click(),
  ]);
}

export async function connectSubnetToRouter(
  page: Page,
  routerName: string,
  networkName: string,
  subnetName: string,
): Promise<void> {
  await openRouterDetail(page, routerName);

  const ipRangeTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await ipRangeTab.click();
  const panel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  const addButton = panel.getByRole('button', { name: /IP 대역 추가|대역 추가|추가|Add/ }).first();
  const [, networksResponse] = await Promise.all([
    page.waitForURL(/\/contrabass\/network\/router\/[^/?]+\/ip-range-add(?:\?.*)?$/),
    page.waitForResponse(response => response.request().method() === 'GET'
      && /\/network\/networks\/router(?:\?|$)/.test(response.url())),
    addButton.click(),
  ]);
  expect(networksResponse.ok(), `연결 가능 세그먼트 목록 HTTP ${networksResponse.status()}`).toBeTruthy();

  const networkSearch = page.getByPlaceholder('항목 이름 또는 값을 입력해 주세요.').first();
  await networkSearch.fill(networkName);
  await networkSearch.press('Enter');
  const networkRow = page.locator('tbody tr').filter({ hasText: networkName }).first();
  await expect(networkRow).toBeVisible({ timeout: 15_000 });
  await networkRow.locator('.ant-radio-wrapper').click();
  const subnetRow = page.locator('tbody tr').filter({ hasText: subnetName }).first();
  await expect(subnetRow).toBeVisible({ timeout: 15_000 });
  await subnetRow.locator('.ant-radio-wrapper').click();

  const responsePromise = page.waitForResponse(response => response.request().method() === 'PUT'
    && /\/network\/routers\/[^/]+\/add-router-interface(?:\?|$)/.test(response.url()),
  { timeout: 30_000 });
  await page.getByRole('button', { name: /추가|Add/, exact: true }).last().click();
  const response = await responsePromise;
  await assertContrabassResponse(response, `라우터 ${routerName} 인터페이스 ${subnetName} 연결`);

  await page.waitForURL(/\/contrabass\/network\/router\/[^/?]+(?:\?.*)?$/, { timeout: 20_000 });
  const updatedTab = page.getByRole('tab', { name: /IP 대역|IP Range|인터페이스/ }).first();
  await updatedTab.click();
  const updatedPanel = page.locator('[role="tabpanel"]:visible, .ant-tabs-tabpane-active').first();
  await expect.poll(async () => (
    await updatedPanel.getByText(networkName, { exact: true }).count()
    + await updatedPanel.getByText(subnetName, { exact: true }).count()
  ), { timeout: 20_000 }).toBeGreaterThan(0);
}

/** api-auto INT-CON-033과 같은 라우터 정적 경로 대상. */
export const ROUTER_STATIC_ROUTE_DESTINATION = '100.100.100.0/24';

const ROUTER_STATIC_ROUTE_TAB = /정적\s*경로|Static Route/;

async function fillRouteField(
  root: Locator,
  label: RegExp,
  placeholder: RegExp,
  value: string,
): Promise<void> {
  const labeled = root.locator('.ant-form-item, .form-item').filter({ hasText: label }).locator('input').first();
  const input = await labeled.isVisible().catch(() => false)
    ? labeled
    : root.getByPlaceholder(placeholder).first();
  await expect(input, `${value} 입력`).toBeVisible({ timeout: 10_000 });
  await input.fill(value);
}

/** 라우터 상세의 정적 경로 탭에 destination CIDR과 Next hop을 등록한다. */
export async function addRouterStaticRoute(
  page: Page,
  routerName: string,
  nexthop: string,
  destination = ROUTER_STATIC_ROUTE_DESTINATION,
): Promise<void> {
  await openRouterDetail(page, routerName);
  const tab = page.getByRole('tab', { name: ROUTER_STATIC_ROUTE_TAB }).first();
  await expect(tab, '정적 경로 탭').toBeVisible({ timeout: 15_000 });
  await tab.click();
  const panel = page.getByRole('tabpanel', { name: ROUTER_STATIC_ROUTE_TAB }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').first());
  const addButton = panel.getByRole('button', { name: /정적 경로 추가|경로 추가|\+\s*생성|생성|추가|Add/ }).first();
  await expect(addButton, '정적 경로 추가').toBeVisible({ timeout: 10_000 });
  await addButton.click();

  const surface = await waitForCreateSurface(page, /정적\s*경로|Static Route/);
  await fillRouteField(surface, /대상|Destination|CIDR/, /CIDR|대상|100\./, destination);
  await fillRouteField(surface, /Next\s*hop|넥스트\s*홉|다음 홉/, /Next|hop|넥스트|다음 홉/, nexthop);

  const responsePromise = page.waitForResponse(response => (
    response.request().method() === 'PUT'
    && /\/network\/routers\/[^/]+\/add-extraroutes(?:\?|$)/.test(response.url())
  ), { timeout: 30_000 });
  const submit = surface.getByRole('button', { name: /^(추가|저장|생성|확인|Add|Save|Create)$/ }).last();
  await expect(submit).toBeEnabled({ timeout: 10_000 });
  await submit.click();
  await assertContrabassResponse(await responsePromise, `라우터 ${routerName} 정적 경로 ${destination}`);

  await expect(panel.getByText(destination, { exact: true }).first()).toBeVisible({ timeout: 20_000 });
  await expect(panel.getByText(nexthop, { exact: true }).first()).toBeVisible({ timeout: 10_000 });
}

/** 라우터 정적 경로를 제거한다. 경로가 없으면 그대로 반환한다. */
export async function removeRouterStaticRoute(
  page: Page,
  routerName: string,
  destination = ROUTER_STATIC_ROUTE_DESTINATION,
): Promise<void> {
  if (!await openParentDetailTab(
    page,
    CONTRABASS_MENU.router.pathPrefix,
    routerName,
    ROUTER_STATIC_ROUTE_TAB,
  )) {
    return;
  }
  const panel = page.getByRole('tabpanel', { name: ROUTER_STATIC_ROUTE_TAB }).first()
    .or(page.locator('.ant-tabs-tabpane-active:visible').first());
  const row = panel.locator('tbody tr').filter({ hasText: destination }).first();
  if (!await row.isVisible().catch(() => false)) return;

  await openDeleteModal(page, row, destination);
  const responsePromise = page.waitForResponse(response => {
    const method = response.request().method();
    return (method === 'PUT' || method === 'DELETE')
      && /\/network\/routers\/[^/]+\/(?:remove-extraroutes|extraroutes|routes)(?:\?|$)/.test(response.url());
  }, { timeout: 30_000 });
  const [, modal] = await Promise.all([
    responsePromise.then(response => assertContrabassResponse(response, `[삭제] 정적 경로 ${destination}`)),
    confirmDelete(page, destination, {}),
  ]);
  await expect(modal).toBeHidden({ timeout: 30_000 });
  await expect(row).toBeHidden({ timeout: 20_000 });
}

async function selectRadioByText(root: Page | Locator, text: RegExp): Promise<void> {
  // Ant Design은 label과 input이 둘 다 '자동 할당'으로 잡혀 .or()가 strict mode에 걸린다.
  const radio = root.locator('.ant-radio-wrapper').filter({ hasText: text }).first();
  await expect(radio).toBeVisible({ timeout: 10_000 });
  await radio.click();
}

export async function createNetworkPort(
  page: Page,
  configuration: NetworkPortConfiguration,
): Promise<void> {
  const securityGroupName = configuration.securityGroupName ?? 'default';
  await openNetworkDetail(page, configuration.networkName);

  const portTab = page.getByRole('tab', { name: /포트|Port/ }).first();
  await selectDetailTab(page, portTab, /포트|Port/);
  await clickListCreate(page);

  // CONT-05_01_14: 모달이 아니라 세그먼트 상세에서 이동하는 전체 페이지.
  const surface = await waitForCreateSurface(page, /포트 생성|Create Port/);
  await waitForContrabassReady(page);

  await fillPlaceholder(surface, /이름을 입력해 주세요/, configuration.portName);
  const descriptionInput = surface.getByPlaceholder(/설명을 입력해 주세요/).first();
  if (await descriptionInput.isVisible().catch(() => false)) {
    await descriptionInput.fill(configuration.description);
  }

  await selectRadioByText(surface, /^자동 할당$|^Auto Assign$/);
  await selectRadioByText(surface, /^일반$|^Normal$/);

  if (configuration.fixedIp) {
    // CONT-05_01_14 (26.4.7): 사용자 지정은 서브넷 드롭다운을 숨기고 고정 IP 입력만 연다.
    const ipCustom = surface.locator('.ant-radio-wrapper')
      .filter({ hasText: /^사용자 지정$|^Custom$/ })
      .last();
    await expect(ipCustom).toBeVisible({ timeout: 10_000 });
    await ipCustom.click();
    const fixedIpInput = surface.locator('.ant-form-item, .form-item').filter({ hasText: /^고정 IP/ }).locator('input').first()
      .or(surface.getByPlaceholder(/고정 IP를 입력해 주세요|고정 IP/).first());
    await expect(fixedIpInput).toBeEnabled({ timeout: 10_000 });
    await fixedIpInput.fill(configuration.fixedIp);
  } else {
    await selectRadioByText(surface, /서브넷 선택|Select Subnet/);
    await selectByLabel(surface, /^서브넷$|Subnet/, configuration.subnetName);
  }

  await setToggle(surface, /포트 보안|Port Security/, true);
  await selectByLabel(surface, /보안 그룹|Security Group/, securityGroupName);

  await submitCreateForm(
    page,
    surface,
    (url, method) => method === 'POST' && /\/network\/ports(?:\?|$)/.test(url),
    `포트 ${configuration.portName} 생성`,
  );

  await expect.poll(async () => {
    if (await portTab.isVisible().catch(() => false)
      && await portTab.getAttribute('aria-selected') !== 'true') {
      await portTab.click();
    }
    return page.locator('tbody tr').filter({ hasText: configuration.portName }).count();
  }, { timeout: 30_000, intervals: [500, 1_000, 2_000] }).toBeGreaterThan(0);
}
