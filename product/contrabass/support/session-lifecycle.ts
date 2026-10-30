import { type Page } from '@playwright/test';

import {
  extendContrabassSessionIfPrompted,
  recoverContrabassSession,
} from './auth';

/** TC 본문 실행 중 만료 안내 모달을 찾는 간격. */
export const CONTRABASS_SESSION_KEEPALIVE_INTERVAL_MS = 2 * 60_000;

let sessionMaintenanceInFlight = false;

/** TC 본문 시작 전: [연장] 또는 이미 로그아웃된 경우에만 재로그인. */
export async function prepareContrabassSessionBeforeTest(page: Page): Promise<void> {
  await recoverContrabassSession(page);
}

/**
 * TC 본문 실행 중: [연장]만 처리한다. 재로그인·URL 이동은 하지 않는다.
 */
export async function maintainContrabassSessionDuringTest(page: Page): Promise<void> {
  if (page.isClosed() || sessionMaintenanceInFlight) return;

  sessionMaintenanceInFlight = true;
  try {
    await extendContrabassSessionIfPrompted(page);
  } finally {
    sessionMaintenanceInFlight = false;
  }
}
