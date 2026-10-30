import { type Page } from '@playwright/test';

import {
  ContrabassResponseError,
  disableCloudViewAutoPopup,
} from '../ui/screen';
import { softenContrabassAuthDuringTest } from './auth';

export function isContrabassAuthError(error: unknown): boolean {
  if (error instanceof ContrabassResponseError) {
    return error.status === 401 || error.status === 403;
  }
  if (error instanceof Error) {
    return /TOKEN_EXPIRED|토큰이 만료|인증 세션이 만료|HTTP 401|HTTP 403|원격 콘솔 API/.test(error.message);
  }
  return false;
}

/** 401/403 시 세션을 갱신한 뒤 같은 동작을 한 번 더 실행한다. */
export async function withContrabassAuthRetry<T>(
  page: Page,
  run: () => Promise<T>,
): Promise<T> {
  try {
    return await run();
  } catch (error) {
    if (!isContrabassAuthError(error)) {
      throw error;
    }
    await softenContrabassAuthDuringTest(page);
    await disableCloudViewAutoPopup(page).catch(() => undefined);
    return await run();
  }
}
