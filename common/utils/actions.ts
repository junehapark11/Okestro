import {
  expect,
  test,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { recordScenarioStep } from '../report/save-scenario-steps';
import { parseStepTitle } from '../report/write-steps-xlsx';
import {
  takeScreenshot,
} from './screenshot';

export const UI_TIMEOUT = 30_000;

const BOOTFACTORY_PRODUCT = 'bootfactory';

/*
 * 스펙 파일 경로에서 제품명을 읽습니다.
 * product/viola/s1/s1.spec.ts → viola
 */
export function productFromTestFile(
  testFile: string,
) {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );
  const match = normalized.match(
    /\/product\/([^/]+)\//,
  );
  const product = match?.[1];

  if (
    !product
    || product === BOOTFACTORY_PRODUCT
  ) {
    return undefined;
  }

  return product;
}

function isOnProduct(
  page: Page,
  product: string,
) {
  const pathname = new URL(
    page.url(),
  ).pathname.toLowerCase();
  const prefix = `/${product.toLowerCase()}`;

  return pathname === prefix
    || pathname.startsWith(`${prefix}/`);
}

// 로그인 화면의 표시 언어를 변경합니다.
export async function selectLanguage(
  page: Page,
  language = '한국어',
) {
  const languageSelector = page
    .getByRole('combobox', {
      name: /언어 변경|Language Change|言語/,
    })
    .or(page.getByRole('combobox'))
    .first();

  await expect(languageSelector).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const current =
    await languageSelector.textContent();

  if (current?.includes(language)) {
    return;
  }

  await languageSelector.click();

  await page
    .getByRole('option', {
      name: language,
      exact: true,
    })
    .click();

  await expect(languageSelector).toContainText(
    language,
    {
      timeout: UI_TIMEOUT,
    },
  );
}

/*
 * 로그인된 콘솔에서 해당 제품 화면으로 전환합니다.
 *
 * `/viola`, `/contrabass`로 직접 이동하면 제품 로그인
 * 화면이 열리므로, `/`에서 헤더 제품 선택으로 바꿉니다.
 */
export async function ensureProduct(
  page: Page,
  product: string,
) {
  if (isOnProduct(page, product)) {
    return;
  }

  const switcher = page
    .getByRole('button', {
      name: /OKESTRO/i,
    })
    .first();

  await expect(switcher).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await switcher.click();

  const option = page
    .getByRole('menuitem', {
      name: new RegExp(product, 'i'),
    })
    .or(
      page.getByRole('option', {
        name: new RegExp(product, 'i'),
      }),
    )
    .or(
      page.getByRole('button', {
        name: new RegExp(`^${product}$`, 'i'),
      }),
    )
    .first();

  await expect(option).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  await expect(page).toHaveURL(
    new RegExp(`/${product}(/|$)`, 'i'),
    {
      timeout: UI_TIMEOUT,
    },
  );

  await expect(
    page.getByRole('menuitem').first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

/*
 * 메뉴 텍스트를 기준으로 실제 클릭할 요소를 찾습니다.
 *
 * 메뉴가 role="menuitem"으로 구성돼 있으면 해당 상위 요소를 반환하고, 그렇지 않으면 텍스트 요소 자체를 반환합니다.
 */
export async function findMenuItem(
  page: Page,
  menuName: string,
): Promise<Locator> {
  const menuLabel = page
    .getByText(menuName, {
      exact: true,
    })
    .filter({
      visible: true,
    })
    .first();

  await expect(menuLabel).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const roleMenuItem = menuLabel.locator(
    'xpath=ancestor-or-self::*[@role="menuitem"][1]',
  );

  if (await roleMenuItem.count() > 0) {
    return roleMenuItem;
  }

  return menuLabel;
}

/*
 * 접혀 있는 상위 메뉴를 펼칩니다.
 */
export async function openMenuGroup(
  page: Page,
  menuName: string,
) {
  const menuItem = await findMenuItem(
    page,
    menuName,
  );

  const expandableMenu = menuItem.locator(
    'xpath=ancestor-or-self::*[@aria-expanded][1]',
  );

  const expandableCount =
    await expandableMenu.count();

  /*
   * aria-expanded 속성이 있는 메뉴
   */
  if (expandableCount > 0) {
    const expanded =
      await expandableMenu.getAttribute(
        'aria-expanded',
      );

    /*
     * 접혀 있을 때만 클릭합니다.
     */
    if (expanded !== 'true') {
      await expandableMenu.click();

      try {
        await expect(
          expandableMenu,
        ).toHaveAttribute(
          'aria-expanded',
          'true',
          {
            timeout: 3_000,
          },
        );
      } catch {
        await expandableMenu.click();
        await expect(
          expandableMenu,
        ).toHaveAttribute(
          'aria-expanded',
          'true',
          {
            timeout: UI_TIMEOUT,
          },
        );
      }
    }

    return;
  }

  /*
   * aria-expanded 속성이 없는 메뉴라면
   * 일반 클릭으로 처리합니다.
   */
  await menuItem.click();
}

/*
 * 본문에 원하는 제목 또는 텍스트가 표시될 때까지 기다립니다.
 *
 * 사이드바와 본문에 같은 텍스트가 있으므로 마지막 요소를 본문 요소로 사용합니다.
 */
export async function waitForMainText(
  page: Page,
  text: string,
) {
  const contentText = page
    .getByText(text, {
      exact: true,
    })
    .last();

  await expect(contentText).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

/*
 * 왼쪽 사이드바 메뉴를 클릭하고 본문에 같은 제목이 나타날 때까지 기다립니다.
 */
export async function clickMenuItem(
  page: Page,
  menuName: string,
  mainText: string | false = menuName,
) {
  const menuItem = await findMenuItem(
    page,
    menuName,
  );

  await expect(menuItem).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await menuItem.scrollIntoViewIfNeeded();
  await menuItem.click();

  if (mainText !== false) {
    await waitForMainText(page, mainText);
  }
}

/*
 * 시나리오의 한 단계를 실행합니다.
 *
 * 단계가 실패하면 리포트에 실패로 남기고 다음 단계를 이어서 진행합니다.
 * 실패한 단계가 하나라도 있으면 시나리오 결과는 실패입니다.
 */
export async function runStep(
  title: string,
  body: () => Promise<void>,
): Promise<boolean> {
  const testInfo = test.info();

  try {
    await test.step(title, body);
    recordScenarioStep(testInfo, {
      ...parseStepTitle(title),
      result: 'pass',
    });
    return true;
  } catch (error) {
    const reason =
      error instanceof Error
        ? error.message
        : String(error);

    const failedStep = parseStepTitle(title);
    const firstLine = reason
      .split(/\r?\n/)
      .map(line => line.trim())
      .find(Boolean) ?? '원인을 확인하지 못했습니다';
    let failedReason = firstLine;

    if (/Target page, context or browser has been closed/i.test(reason)) {
      failedReason = '브라우저 또는 페이지가 종료되었습니다';
    } else if (/toHaveCount\(expected\) failed/i.test(reason)) {
      failedReason = '기대한 리소스 개수와 일치하지 않습니다';
    } else if (
      /toBeVisible\(\) failed/i.test(reason)
      || /element\(s\) not found/i.test(reason)
    ) {
      failedReason = '화면 요소를 찾지 못했습니다';
    }

    if (failedReason.length > 160) {
      failedReason = `${failedReason.slice(0, 157)}...`;
    }

    console.log(
      `FAILED_STEP\t${failedStep.tcId}\t${failedStep.tcName}\t${failedReason}`,
    );

    recordScenarioStep(testInfo, {
      ...failedStep,
      result: 'fail',
      error: reason,
    });

    /*
     * 소프트 어서션으로 기록해야
     * 남은 단계를 실행하면서도 결과가 실패로 남습니다.
     * 메시지는 failure-summary에서 "tc_id | error 원인"으로 그대로 씁니다.
     */
    expect
      .soft(false, `${failedStep.tcId} | ${failedReason}`)
      .toBe(true);
    return false;
  }
}

/*
 * 단계별 스크린샷을 촬영합니다.
 */
export async function captureStep(
  page: Page,
  testInfo: TestInfo,
  screenshotName: string,
) {
  await takeScreenshot(
    page,
    testInfo,
    screenshotName,
    {
      fullPage: false,
    },
  );
}
