import {
  expect,
  test,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  drainResourceLog,
} from '../logging/test-log';
import {
  isViolaResourceDeleteTest,
} from '../reporting/paths';
import {
  parseStepTitle,
  recordScenarioStep,
  saveScenarioStepsXlsx,
} from '../reporting/scenario-steps';
import {
  normalizeDeleteFailureReport,
} from '../reporting/delete-failure-report';
import {
  popCurrentTcId,
  pushCurrentTcId,
} from './current-tc';
import {
  captureStepFailure,
} from './failure-capture';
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
  const { tcId } = parseStepTitle(title);
  // 증적 파일명에 붙일 TC ID. runStep 밖에서 찍는 캡처는 테스트 제목에서 읽는다.
  const tcDepth = pushCurrentTcId(testInfo, tcId);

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
    const failedReason = clipFailureReason(summarizeFailure(reason));

    console.log(
      `FAILED_STEP\t${failedStep.tcId}\t${failedStep.tcName}\t${failedReason}`,
    );

    // 다음 단계가 화면을 바꾸기 전에, 실패한 TC 이름으로 실패 화면을 남깁니다.
    await captureStepFailure(testInfo, failedStep.tcId);

    recordScenarioStep(testInfo, {
      ...failedStep,
      result: 'fail',
      error: failedReason,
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
  } finally {
    popCurrentTcId(testInfo, tcDepth);

    for (const line of drainResourceLog()) {
      process.stdout.write(`${line}\n`);
    }

    if (!isViolaResourceDeleteTest(testInfo.file)) {
      await saveScenarioStepsXlsx(testInfo);
    }
  }
}

function summarizeFailure(reason: string): string {
  const deleteReport = normalizeDeleteFailureReport(reason);
  if (deleteReport) {
    return deleteReport;
  }

  if (/Target page, context or browser has been closed/i.test(reason)) {
    return '브라우저 또는 페이지가 종료되었습니다';
  }

  if (/toHaveAttribute\(expected\) failed/i.test(reason)) {
    return describeAttributeFailure(reason);
  }

  if (/waitForResponse: Timeout \d+ms exceeded/i.test(reason)) {
    return describeResponseTimeout(reason);
  }

  if (/toHaveCount\(expected\) failed/i.test(reason)) {
    const expected = messageField(reason, 'Expected');
    const received = messageField(reason, 'Received');
    if (expected && received) {
      return `${locatorPhrase(reason)} 개수가 기대와 다릅니다. 기대 ${cleanQuoted(expected)}, 실제 ${cleanQuoted(received)}`;
    }
    return '기대한 리소스 개수와 일치하지 않습니다';
  }

  if (
    /toBeVisible\(\) failed/i.test(reason)
    || /element\(s\) not found/i.test(reason)
  ) {
    const target = locatorPhrase(reason);
    return target === '화면 요소'
      ? '화면 요소를 찾지 못했습니다'
      : `${withSubject(target)} 화면에 없습니다`;
  }

  return reason
    .split(/\r?\n/)
    .map(line => line.trim())
    .find(Boolean) ?? '원인을 확인하지 못했습니다';
}

function describeAttributeFailure(reason: string): string {
  const target = locatorPhrase(reason);
  const expected = cleanQuoted(messageField(reason, 'Expected'));
  const received = cleanQuoted(
    messageField(reason, 'Received')
    ?? reason.match(/unexpected value "([^"]*)"/)?.[1],
  );
  const attribute = /aria-selected="/.test(reason)
    ? 'aria-selected'
    : reason.match(/(aria-[a-z0-9-]+)="/)?.[1];

  if (attribute === 'aria-selected' && expected === 'true' && received === 'false') {
    return `${withSubject(target)} 선택되지 않았습니다. aria-selected 기대 true, 실제 false`;
  }

  const name = attribute ? `${attribute} ` : '';
  return `${target} ${name}속성이 기대와 다릅니다. 기대 ${expected}, 실제 ${received}`;
}

function describeResponseTimeout(reason: string): string {
  const timeoutMs = reason.match(/Timeout (\d+)ms exceeded/)?.[1];
  const seconds = timeoutMs ? Math.round(Number(timeoutMs) / 1000) : 0;
  const wait = seconds > 0 ? `${seconds}초 안에 ` : '';
  const url = reason.match(/https?:\/\/\S+/)?.[0]?.replace(/[),.;]+$/, '');
  if (url) return `${url} 응답을 ${wait}받지 못했습니다`;
  return `기다리던 API 응답을 ${wait}받지 못했습니다`;
}

function locatorPhrase(reason: string): string {
  const role = reason.match(/getByRole\('(\w+)',\s*\{\s*name:\s*(?:\/([^/]+)\/|['"]([^'"]+)['"])/);
  if (!role) return '화면 요소';
  const name = (role[2] ?? role[3] ?? '').split('|')[0].trim();
  const noun = role[1] === 'tab'
    ? '탭'
    : role[1] === 'button'
      ? '버튼'
      : role[1] === 'link'
        ? '링크'
        : '요소';
  return name ? `${name} ${noun}` : noun;
}

function messageField(reason: string, label: string): string | undefined {
  return reason.match(new RegExp(`^${label}:\\s*(.+)$`, 'm'))?.[1]?.trim();
}

function cleanQuoted(value: string | undefined): string {
  return value?.replace(/^["']|["']$/g, '').trim() || '확인 불가';
}

function withSubject(name: string): string {
  const last = name.charCodeAt(name.length - 1);
  const hasBatchim = last >= 0xac00 && last <= 0xd7a3 && (last - 0xac00) % 28 !== 0;
  return `${name}${hasBatchim ? '이' : '가'}`;
}

function clipFailureReason(reason: string): string {
  if (reason.includes('\n')) {
    return reason
      .split(/\r?\n/)
      .map(line => (
        line.length > 240
          ? `${line.slice(0, 237)}...`
          : line
      ))
      .join('\n');
  }

  return reason.length > 240
    ? `${reason.slice(0, 237)}...`
    : reason;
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
