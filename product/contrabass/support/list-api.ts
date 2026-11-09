import type { Page } from '@playwright/test';
import { openContrabassList } from '../ui/menu';
import { ContrabassResponseError, isSuccessfulReturnCode } from '../ui/screen';
import { extendContrabassSessionIfPrompted } from './auth';

export const LIST_API_HEADER_NAMES = [
  'accept',
  'accept-language',
  'authorization',
  'x-project-id',
  'x-project-name',
  'x-provider-id',
  'x-provider-name',
] as const;

export async function captureListHeaders(
  page: Page,
  uiPath: string,
  apiPath: string,
  expectedProject?: string,
): Promise<Record<string, string>> {
  const requestPromise = page.waitForRequest(request => {
    try {
      return request.method() === 'GET' && new URL(request.url()).pathname === apiPath;
    } catch {
      return false;
    }
  }, { timeout: 60_000 });
  void requestPromise.catch(() => undefined);
  await openContrabassList(page, uiPath, expectedProject);
  const source = (await requestPromise).headers();
  const headers: Record<string, string> = {};
  for (const name of LIST_API_HEADER_NAMES) {
    if (source[name]) headers[name] = source[name];
  }
  if (!headers.authorization) {
    const authorization = await authorizationFromCookie(page);
    if (authorization) headers.authorization = authorization;
  }
  if (!headers.authorization) {
    throw new Error(`${apiPath} 상태 확인에 필요한 인증 헤더를 확인하지 못했습니다.`);
  }
  return headers;
}

export async function authorizationFromCookie(page: Page): Promise<string | undefined> {
  const accessToken = (await page.context().cookies()).find(cookie => (
    cookie.name === 'accessToken'
  ))?.value;
  return accessToken ? `Bearer ${accessToken}` : undefined;
}

async function currentListHeaders(
  page: Page,
  base: Record<string, string>,
): Promise<Record<string, string>> {
  const headers = { ...base };
  const authorization = await authorizationFromCookie(page);
  if (authorization) headers.authorization = authorization;
  return headers;
}

export function isListAuthError(error: unknown): boolean {
  return error instanceof ContrabassResponseError
    && (error.status === 401 || error.status === 403);
}

export async function fetchNamedRecordsFresh(
  page: Page,
  apiPath: string,
  headers: Record<string, string>,
  recapture: () => Promise<Record<string, string>>,
  recoverAuthentication?: () => Promise<void>,
): Promise<{ records: Record<string, unknown>[]; headers: Record<string, string> }> {
  const next = await currentListHeaders(page, headers);
  try {
    return { records: await fetchNamedRecords(page, apiPath, next), headers: next };
  } catch (error) {
    if (!isListAuthError(error)) throw error;
    const extended = await extendContrabassSessionIfPrompted(page);
    if (!extended && recoverAuthentication) await recoverAuthentication();
    const refreshed = await currentListHeaders(page, await recapture());
    try {
      return { records: await fetchNamedRecords(page, apiPath, refreshed), headers: refreshed };
    } catch (retryError) {
      if (!extended || !recoverAuthentication || !isListAuthError(retryError)) throw retryError;
      await recoverAuthentication();
      const recovered = await currentListHeaders(page, await recapture());
      return { records: await fetchNamedRecords(page, apiPath, recovered), headers: recovered };
    }
  }
}

async function fetchNamedRecords(
  page: Page,
  apiPath: string,
  headers: Record<string, string>,
): Promise<Record<string, unknown>[]> {
  const endpoint = new URL(apiPath, page.url());
  endpoint.searchParams.set('size', '2000');
  endpoint.searchParams.set('page', '0');
  const response = await page.request.get(endpoint.toString(), {
    headers,
    timeout: 30_000,
  });
  if (new URL(response.url()).pathname.includes('/login')) {
    throw new ContrabassResponseError(`${apiPath} 목록 요청이 로그인 화면으로 이동했습니다.`, 401);
  }
  if (!response.ok()) {
    throw new ContrabassResponseError(
      `${apiPath} 목록 요청이 실패했습니다. HTTP ${response.status()}`,
      response.status(),
    );
  }
  const payload = await response.json() as Record<string, unknown>;
  if (!isSuccessfulReturnCode(payload.returnCode)) {
    throw new Error(`${apiPath} returnCode가 실패입니다: ${JSON.stringify(payload.returnCode)}`);
  }
  if (!Array.isArray(payload.data)) {
    throw new Error(`${apiPath} 응답에 data 배열이 없습니다.`);
  }
  return payload.data.filter((item): item is Record<string, unknown> => (
    Boolean(item) && typeof item === 'object' && !Array.isArray(item)
  ));
}
