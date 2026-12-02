import {
  expect,
  type APIResponse,
  type Locator,
  type Page,
  type Request,
  type Response,
} from '@playwright/test';
import { softenContrabassAuthDuringTest } from './auth';
import { isContrabassAuthError } from './session-retry';
import { isSuccessfulReturnCode, assertContrabassResponse } from '../ui/screen';
import {
  openContrabassList,
  isContrabassListPath,
  contrabassMenuForPath,
  openContrabassMenuList,
  clickListRefresh,
  refreshContrabassMenuList,
} from '../ui/menu';
import {
  openRowAction,
  applySearch,
  optionalRow,
  openParentDetailTab,
  selectDetailTab,
} from '../ui/table';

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

export async function openDeleteModal(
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

export async function confirmDelete(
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
  for (const value of Object.values(body ?? {})) {
    if (!Array.isArray(value) || value.length === 0) continue;
    // 인증서 삭제는 secretIds: [{ id, projectId }] 형태로 전달된다.
    const ids = value.map(item => {
      const id = typeof item === 'string'
        ? item
        : item && typeof item === 'object' && !Array.isArray(item)
          ? (item as { id?: unknown }).id
          : undefined;
      return typeof id === 'string' && id.trim() ? id : undefined;
    });
    if (ids.every((id): id is string => id !== undefined)) return ids;
  }
  return [];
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

export async function deleteRow(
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
  let response = await page.request.get(endpoint.toString(), {
    headers,
    timeout: 30_000,
  });
  let records: Awaited<ReturnType<typeof namedListRecords>>;
  try {
    records = await namedListRecords(response);
  } catch (error) {
    if (!isContrabassAuthError(error)) throw error;
    await softenContrabassAuthDuringTest(page, headers);
    response = await page.request.get(endpoint.toString(), {
      headers,
      timeout: 30_000,
    });
    records = await namedListRecords(response);
  }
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

  for (let authAttempt = 0; authAttempt < 2; authAttempt += 1) {
    let response: APIResponse;
    try {
      response = await page.request.get(endpoint.toString(), {
        headers: await currentDeleteListHeaders(page, baseHeaders),
        timeout: 30_000,
      });
    } catch (error) {
      throw new Error('목록 API 네트워크 요청이 실패했습니다.', { cause: error });
    }
    try {
      const records = await namedListRecords(response);
      const record = records.find(item => item.name === name);
      if (!record && records.length >= 2000) {
        throw new Error(`${apiPath} 목록이 한 페이지(2000건)를 채워 "${name}"가 없는지 판단할 수 없습니다.`);
      }
      return record;
    } catch (error) {
      if (authAttempt === 0 && isContrabassAuthError(error)) {
        await softenContrabassAuthDuringTest(page, baseHeaders);
        continue;
      }
      throw error;
    }
  }
  return undefined;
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

/** 목록에 행이 있어 삭제를 시도했으면 true, 없어 건너뛰면 false */
export async function deleteListResource(
  page: Page,
  path: string,
  name: string,
  options: DeleteResourceOptions = {},
): Promise<boolean> {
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
    return false;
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
    return true;
  }
  if (options.continueWhenRowGone) return true;

  await expectUiRowGone(
    uiRow,
    `"${name}" 삭제 후 화면 목록에서 행이 사라지지 않았습니다`,
    refreshListOnce,
    options.timeout ?? 5 * 60_000,
  );
  return true;
}

/** 상세 화면을 여는 동안 나간 Contrabass GET 요청에서 인증·프로젝트·프로바이더 헤더를 잡는다. */
async function openDetailTabWithHeaders(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
): Promise<{ panel: Locator | undefined; headers: Record<string, string> | undefined }> {
  let headers: Record<string, string> | undefined;
  const capture = (request: Request) => {
    if (request.method() !== 'GET') return;
    try {
      if (!new URL(request.url()).pathname.startsWith('/v1/contrabass/')) return;
    } catch {
      return;
    }
    const candidate = namedListHeaders(request);
    if (candidate.authorization && candidate['x-provider-id'] && candidate['x-project-id']) headers = candidate;
  };
  page.on('request', capture);
  try {
    const panel = await openParentDetailTab(page, listPath, parentName, tabName, true);
    return { panel, headers };
  } finally {
    page.off('request', capture);
  }
}

/**
 * 부모 상세 탭에서 하위 자원을 화면 클릭으로 삭제한다. 삭제했으면 true, 대상이 없어 건너뛰면 false.
 * absenceApiPath가 있으면 존재 여부는 그 목록 API(GET)로만 판단하고, 화면에 행이 없다고 건너뛰지 않는다.
 */
export async function deleteDetailTabResource(
  page: Page,
  listPath: string,
  parentName: string,
  tabName: RegExp,
  resourceName: string,
  absenceApiPath?: string,
): Promise<boolean> {
  const tab = page.getByRole('tab', { name: tabName }).first();
  const refreshTab = async (message: string) => {
    await selectDetailTab(page, tab, tabName);
    if (await clickListRefresh(page)) return;
    if (!await openParentDetailTab(page, listPath, parentName, tabName, true)) {
      throw new Error(message);
    }
  };

  if (absenceApiPath) {
    const { panel, headers } = await openDetailTabWithHeaders(page, listPath, parentName, tabName);
    if (!headers) {
      throw new Error(`요청 헤더를 잡지 못해 "${resourceName}"가 ${absenceApiPath}에 있는지 판단할 수 없습니다.`);
    }
    const record = await readNamedListRecord(page, headers, absenceApiPath, resourceName);
    if (!record) return false;
    if (!panel) {
      throw new Error(`"${resourceName}"가 목록 API에 남아 있지만 상위 자원 "${parentName}" 상세 화면을 열지 못했습니다.`);
    }
    const row = panel.getByRole('row')
      .filter({ has: page.getByRole('cell').getByText(resourceName, { exact: true }) });
    // 상세 화면이 늦게 그려지며 첫 탭으로 돌아가는 경우가 있어, 탭을 다시 고르고 한 번 더 찾는다.
    const findRow = async () => {
      await selectDetailTab(page, tab, tabName);
      await applySearch(page, resourceName);
      return row.first().waitFor({ state: 'visible', timeout: 15_000 })
        .then(() => true).catch(() => false);
    };
    if (!await findRow() && !await findRow()) {
      throw new Error(`"${resourceName}"가 목록 API에 남아 있지만 화면에서 행을 찾지 못했습니다.`);
    }
    const rowCount = await row.count();
    if (rowCount !== 1) {
      throw new Error(`"${resourceName}" 이름이 정확히 같은 행이 ${rowCount}개라 삭제할 행을 정할 수 없습니다.`);
    }
    await deleteRow(page, row, resourceName, {});
    await assertAbsentFromListApi(page, headers, absenceApiPath, resourceName, 5 * 60_000);
    await warnIfUiRowRemains(row, resourceName, () => refreshTab(`"${resourceName}" 화면 갱신에 실패했습니다`));
    return true;
  }

  const panel = await openParentDetailTab(page, listPath, parentName, tabName);
  if (!panel) return false;
  await applySearch(page, resourceName);
  const row = panel.getByRole('row', { name: resourceName });
  if (await row.count() === 0) return false;
  await deleteRow(page, row.first(), resourceName, {});

  const message = `"${resourceName}" 삭제 후 화면에서 행이 사라지지 않았습니다`;
  await expectUiRowGone(row, message, () => refreshTab(message), 5 * 60_000);
  return true;
}
