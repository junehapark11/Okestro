/*
 * 실패 증적 캡처.
 *
 * runStep은 실패해도 다음 단계를 이어서 실행하므로, 테스트 teardown에서 찍으면
 * 실패 이후 화면이 찍히고 파일명도 테스트 제목의 첫 TC ID로 붙습니다.
 * 그래서 runStep이 실패한 순간에 그 TC ID로 `<TC ID>-failure.png`를 남깁니다.
 * page는 제품 fixture가 테스트마다 등록합니다(등록하지 않은 제품은 캡처하지 않음).
 */
import type {
  Page,
  TestInfo,
} from '@playwright/test';

import {
  takeScreenshot,
} from './screenshot';

const pages = new Map<string, Page>();
const capturedTests = new Set<string>();

export function registerFailureCapturePage(
  testInfo: TestInfo,
  page: Page,
): void {
  pages.set(testInfo.testId, page);
  capturedTests.delete(testInfo.testId);
}

export function releaseFailureCapturePage(
  testInfo: TestInfo,
): void {
  pages.delete(testInfo.testId);
  capturedTests.delete(testInfo.testId);
}

/** runStep 실패 시점에 캡처한 적이 있는지 (teardown 중복 캡처 방지용) */
export function hasStepFailureCapture(
  testInfo: TestInfo,
): boolean {
  return capturedTests.has(testInfo.testId);
}

export async function captureStepFailure(
  testInfo: TestInfo,
  tcId: string,
): Promise<void> {
  const page = pages.get(testInfo.testId);

  if (!page || page.isClosed()) return;

  try {
    // tcId가 비면 takeScreenshot이 현재 TC(테스트 제목) 접두를 붙입니다.
    await takeScreenshot(page, testInfo, tcId ? `${tcId}-failure` : 'failure');
    capturedTests.add(testInfo.testId);
  } catch (error) {
    console.warn('[failure-capture] 단계 실패 스크린샷 저장 실패:', error);
  }
}
