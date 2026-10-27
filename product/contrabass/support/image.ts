import {
  expect,
  type Locator,
  type Page,
  type Request,
  type Response,
} from '@playwright/test';
import { isSuccessfulReturnCode } from '../ui/screen';
import {
  openContrabassList,
  CONTRABASS_MENU,
  openContrabassMenuList,
  clickListRefresh,
  refreshContrabassMenuList,
} from '../ui/menu';
import { findTableRow, optionalRow } from '../ui/table';

export const IMAGE_LIST_API_PATH = '/v1/contrabass/admin/compute/images';
export const IMAGE_UPLOAD_TIMEOUT_MS = 30 * 60_000;

/** ACTIVE가 되면 바로 다음으로 가도록 처음엔 짧게, 이후엔 10초 간격으로 확인한다. */
function imageStatusPollDelayMs(polls: number): number {
  if (polls < 3) return 2_000;
  if (polls < 6) return 5_000;
  return 10_000;
}
const IMAGE_ID_MISSING_MS = 5 * 60_000;
export const IMAGE_TERMINAL_FAILURE_STATUSES = new Set([
  'error',
  'failed',
  'killed',
  'deleted',
  'deactivated',
  'pending_delete',
]);

export type ContrabassImageRecord = {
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

export class ImageUploadTerminalError extends Error {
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

export function imageRecord(value: unknown): ContrabassImageRecord | undefined {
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
