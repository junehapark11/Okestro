import { expect, type Locator, type Page, type TestInfo } from '@playwright/test';

import { captureStep, clickMenuItem, openMenuGroup } from '../../../../common/utils/actions';
import { step } from '../../../../common/logging/contrabass-run-log';
import { waitForContrabassListReady } from '../../ui/screen';

const ENGINE_MENU = 'CONTRABASS 엔진';
const INVALID_VIP = '11111111';
const INVALID_REAL_IP = '1';
const CONNECTION_FAILED = /연결할 수 없습니다\.\s*정보를 다시 확인해 주세요\./;

/** 엔진 추가 창. 모달이면 모달 안에서, 아니면 화면 전체에서 찾는다. */
async function engineForm(page: Page): Promise<Locator> {
  const modal = page.locator('.ant-modal:visible').last();
  return await modal.isVisible().catch(() => false) ? modal : page.locator('body');
}

async function engineCount(page: Page): Promise<string> {
  const total = page.getByText(/전체 수/).filter({ visible: true }).first();
  await expect(total).toBeVisible({ timeout: 20_000 });
  return (await total.innerText()).replace(/\s+/g, ' ').trim();
}

/** 주황색 버튼인지 본다. 비활성 버튼은 회색이라 여기서 걸러진다. */
async function buttonBackground(button: Locator): Promise<{ text: string; isOrange: boolean }> {
  const text = await button.evaluate(element => getComputedStyle(element).backgroundColor);
  const [red = 0, green = 0, blue = 0] = (text.match(/[\d.]+/g) ?? []).map(Number);
  return { text, isOrange: red >= 200 && green >= 60 && green <= 170 && blue <= 90 };
}

/**
 * INT-CON-065 엔진 연결 실패 확인.
 * 관리 > CONTRABASS 엔진 → 연결 → Mole 연결 정보에 잘못된 IP 입력 → 연결 확인
 * → 실패 문구와 하단 연결 버튼(활성·주황색) 확인 → 취소.
 * 기존 엔진 설정에 영향을 주지 않도록 연결 버튼은 절대 누르지 않고, 목록 개수가 그대로인지 확인한다.
 */
export async function checkEngineConnectionFailure(page: Page, testInfo: TestInfo): Promise<void> {
  const countBefore = await step(1, 3, '엔진 연결 창 열기', async () => {
    await openMenuGroup(page, '관리');
    await clickMenuItem(page, ENGINE_MENU);
    await waitForContrabassListReady(page);
    const count = await engineCount(page);
    await page.getByRole('button', { name: /연결$/ }).filter({ visible: true }).first().click();
    await expect(page.getByText('Mole 연결 정보', { exact: true }).first()).toBeVisible({ timeout: 20_000 });
    return count;
  });

  const form = await engineForm(page);
  try {
    await step(2, 3, '잘못된 IP로 연결 확인', async () => {
      const vipInput = form.getByPlaceholder(/에이전트 vIP/i)
        .or(form.getByText(/^에이전트 vIP/i).locator('xpath=following::input[1]'))
        .first();
      const realIpInput = form.getByText('Real IP', { exact: true }).first().locator('xpath=following::input[1]');
      await vipInput.fill(INVALID_VIP);
      await realIpInput.fill(INVALID_REAL_IP);
      // 창 안에 연결 정보 영역마다 "연결 확인"이 있어 Mole 영역 바로 뒤의 버튼만 누른다.
      await form.getByText('Mole 연결 정보', { exact: true }).first()
        .locator('xpath=following::button[normalize-space()="연결 확인"][1]')
        .click();
      await expect(form.getByText(CONNECTION_FAILED).first(), '연결 실패 문구가 보여야 합니다.')
        .toBeVisible({ timeout: 60_000 });
    });

    await step(3, 3, '연결 버튼 활성 확인', async () => {
      const connectButton = form.getByRole('button', { name: /^연결$/ }).filter({ visible: true }).last();
      await connectButton.scrollIntoViewIfNeeded();
      await expect(connectButton, '연결 실패 후에도 연결 버튼이 활성이어야 합니다.').toBeEnabled();
      await expect.poll(async () => (await buttonBackground(connectButton)).isOrange, {
        message: `연결 버튼이 주황색이어야 합니다. 실제 색상: ${(await buttonBackground(connectButton)).text}`,
        timeout: 5_000,
      }).toBe(true);
      await captureStep(page, testInfo, 'INT-CON-065-connection-failed');
    });
  } finally {
    await form.getByRole('button', { name: /^취소$/ }).filter({ visible: true }).last().click().catch(() => undefined);
    await page.getByText('Mole 연결 정보', { exact: true }).first()
      .waitFor({ state: 'hidden', timeout: 10_000 }).catch(() => undefined);
  }

  await expect(page.getByText('Mole 연결 정보', { exact: true }).first(), '취소 후 연결 창이 닫혀야 합니다.').toBeHidden();
  await expect.poll(() => engineCount(page), { message: '취소 후 엔진 개수가 그대로여야 합니다.', timeout: 15_000 })
    .toBe(countBefore);
}
