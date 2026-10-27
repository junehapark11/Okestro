import { expect, type Page, type Response } from '@playwright/test';
import { warn } from '../../../common/log/contrabass-run-log';

export function isSuccessfulReturnCode(value: unknown): boolean {
  if (value === undefined) return true;

  const normalized = typeof value === 'string' && value.trim() !== ''
    ? Number(value)
    : value;

  return typeof normalized === 'number'
    && Number.isInteger(normalized)
    && (normalized === 0 || (normalized >= 200 && normalized < 300));
}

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
