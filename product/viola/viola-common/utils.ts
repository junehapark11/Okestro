import {
  expect,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';

import {
  UI_TIMEOUT,
  clickTab,
  ensureProduct,
  globToRegExp,
} from '../../../common/utils/actions';

import {
  reportArtifactPath,
} from '../../../common/utils/screenshot';

/* 우측 상단 클러스터 선택 팝업에서 CLUSTER_NAME을 선택하고 적용합니다. */
export async function selectViolaNavigatorCluster(
  page: Page,
) {
  const clusterName = process.env.CLUSTER_NAME?.trim();

  if (!clusterName) {
    throw new Error(
      '.env 파일에 CLUSTER_NAME 값을 설정해주세요',
    );
  }

  const navigator = page
    .locator('.btn-navigator')
    .filter({
      visible: true,
    });
  const currentCluster = navigator.locator(
    '.btn-navigator-name .name-main',
  );

  await expect(currentCluster).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(currentCluster).toHaveText(/\S/, {
    timeout: UI_TIMEOUT,
  });

  if ((await currentCluster.innerText()).trim() === clusterName) {
    return;
  }

  await navigator.click({
    timeout: UI_TIMEOUT,
  });

  const popover = page
    .locator('.ant-popover')
    .filter({
      has: page.getByText('클러스터 선택', {
        exact: true,
      }),
      visible: true,
    });

  await expect(popover).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await popover.getByRole('textbox').fill(clusterName, {
    timeout: UI_TIMEOUT,
  });

  const option = popover.getByText(clusterName, {
    exact: true,
  });

  await expect(
    option,
    `클러스터 선택 팝업에 "${clusterName}" 클러스터가 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click({
    timeout: UI_TIMEOUT,
  });
  await popover.getByRole('button', {
    name: '확인',
    exact: true,
  }).click({
    timeout: UI_TIMEOUT,
  });

  await expect(popover).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  await expect(currentCluster).toHaveText(clusterName, {
    timeout: UI_TIMEOUT,
  });
}

/* 현재 세션에서 .env의 CLUSTER_NAME 클러스터를 선택합니다. */
export async function ensureViolaCluster(page: Page): Promise<void> {
  await selectViolaNavigatorCluster(page);
}

/* .env의 NAMESPACE 값을 읽습니다. */
export function getNamespace() {
  const namespace = process.env.NAMESPACE;

  if (!namespace) {
    throw new Error(
      '.env 파일에 NAMESPACE 값을 설정해주세요',
    );
  }

  return namespace;
}

function toNamePattern(
  name?: string | RegExp,
) {
  if (!name) {
    return undefined;
  }

  if (typeof name === 'string' && name.includes('*')) {
    return globToRegExp(name);
  }

  return name;
}

/* NAMESPACE에 해당하는 테이블 행을 반환합니다. name이 있으면 해당 이름(글롭 가능)도 함께 맞춥니다. */
export function namespaceTableRows(
  page: Page,
  namespace = getNamespace(),
  name?: string | RegExp,
) {
  let rows = page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page.locator('td').getByText(namespace, {
        exact: true,
      }),
    });

  const pattern = toNamePattern(name);

  if (pattern) {
    rows = rows.filter({
      has: page.getByRole('button', {
        name: pattern,
      }),
    });
  }

  return rows;
}

/* NAMESPACE와 이름 패턴에 맞는 행을 확인합니다. count를 넘기면 개수까지, [min, max]면 그 구간인지, 생략하면 1개 이상인지만 봅니다. status가 있으면 상태도 맞춥니다. */
export async function expectTableNameCount(
  page: Page,
  name: string | RegExp,
  count: number | readonly [number, number],
  status?: string | RegExp,
): Promise<void>;
export async function expectTableNameCount(
  page: Page,
  name: string | RegExp,
  status?: string | RegExp,
): Promise<void>;
export async function expectTableNameCount(
  page: Page,
  name: string | RegExp,
  countOrStatus?:
    | number
    | readonly [number, number]
    | string
    | RegExp,
  status?: string | RegExp,
) {
  const isRange = Array.isArray(countOrStatus);
  const count =
    typeof countOrStatus === 'number'
      ? countOrStatus
      : undefined;
  const range = isRange
    ? countOrStatus
    : undefined;
  const resolvedStatus: string | RegExp | undefined =
    typeof countOrStatus === 'number' || isRange
      ? status
      : typeof countOrStatus === 'string'
        || countOrStatus instanceof RegExp
        ? countOrStatus
        : undefined;

  const namespace = getNamespace();
  let rows = namespaceTableRows(
    page,
    namespace,
    name,
  );

  if (resolvedStatus) {
    rows = rows.filter({
      hasText: resolvedStatus,
    });
  }

  if (count === undefined && range === undefined) {
    const target = resolvedStatus
      ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 없습니다`
      : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 없습니다`;

    await expect(
      rows.first(),
      target,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    return;
  }

  if (range) {
    const [min, max] = range;
    const target = resolvedStatus
      ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 ${min}~${max}개가 아닙니다`
      : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 ${min}~${max}개가 아닙니다`;

    await expect(async () => {
      const actual = await rows.count();

      expect(
        actual,
        target,
      ).toBeGreaterThanOrEqual(min);
      expect(
        actual,
        target,
      ).toBeLessThanOrEqual(max);
    }).toPass({
      timeout: UI_TIMEOUT,
    });
    return;
  }

  if (count === undefined) {
    return;
  }

  const target = resolvedStatus
    ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 ${count}개가 아닙니다`
    : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 ${count}개가 아닙니다`;

  await expect(
    rows,
    target,
  ).toHaveCount(count, {
    timeout: UI_TIMEOUT,
  });
}

function tableRowsByName(
  page: Page,
  name: string | RegExp,
) {
  const pattern = toNamePattern(name);

  return page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page.getByRole('button', {
        name: pattern,
      }),
    });
}

/*
 * PV/PVC 목록에서 이름 패턴에 맞는 행이 모두 Bound인지 확인합니다.
 */
export async function expectVolumeBound(
  page: Page,
  name: string | RegExp = 'bqa-s2-*',
) {
  const rows = tableRowsByName(
    page,
    name,
  );

  await expect(
    rows.first(),
    `이름 "${String(name)}"에 해당하는 볼륨이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const count = await rows.count();
  const boundRows = rows.filter({
    hasText: 'BOUND',
  });

  await expect(
    boundRows,
    `이름 "${String(name)}"에 해당하는 행 ${count}개가 모두 Bound가 아닙니다`,
  ).toHaveCount(count, {
    timeout: UI_TIMEOUT,
  });
}

function parsePaginationTotal(
  text: string,
) {
  const match = text
    .replaceAll(',', '')
    .match(/(\d+)\s*$/);

  if (!match) {
    throw new Error(
      `전체 수를 읽지 못했습니다: "${text}"`,
    );
  }

  return Number(match[1]);
}

export async function expectStatusCountMatchesTotal(
  page: Page,
  status = 'RUNNING',
  section = '파드',
) {
  const block = page
    .locator('div')
    .filter({
      has: page.getByText(section, {
        exact: true,
      }),
    })
    .filter({
      has: page.locator('p.pagination-total'),
    })
    .last();

  const table = block
    .locator('table')
    .filter({
      visible: true,
    })
    .first();
  const statusRows = table
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      hasText: status,
    });
  const totalLabel = block
    .locator('p.pagination-total')
    .filter({
      visible: true,
    })
    .first();

  await expect(totalLabel).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await expect(async () => {
    const statusCount = await statusRows.count();
    const total = parsePaginationTotal(
      await totalLabel.innerText(),
    );

    expect(
      statusCount,
      `${section} 테이블의 "${status}" 행 수(${statusCount})가 전체 수(${total})와 다릅니다`,
    ).toBe(total);
  }).toPass({
    timeout: UI_TIMEOUT,
  });
}

/* 삭제 확인 팝업에서 확인 후 삭제를 확정합니다. */
async function confirmDeleteSelection(
  page: Page,
) {
  const deleteButton = page.getByRole(
    'button',
    {
      name: 'delete',
    },
  );

  await expect(deleteButton).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await deleteButton.click();

  const dialog = page.getByRole('dialog');

  const scope =
    (await dialog.count()) > 0
      ? dialog.last()
      : page.locator('body');

  const confirmCheckbox = scope
    .locator('label.ant-checkbox-wrapper')
    .filter({
      hasText: '확인했습니다',
    })
    .first();

  await expect(confirmCheckbox).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await confirmCheckbox.click();

  await expect(
    confirmCheckbox.locator(
      'input[type="checkbox"]',
    ),
  ).toBeChecked({
    timeout: UI_TIMEOUT,
  });

  const confirmDelete = scope
    .getByRole('button', {
      name: '삭제',
      exact: true,
    })
    .last();

  await expect(confirmDelete).toBeEnabled({
    timeout: UI_TIMEOUT,
  });

  await confirmDelete.click();
}

/* 테이블 위쪽 N개 행을 선택하고 삭제합니다. */
export async function deleteTopTableRows(
  page: Page,
  count = 2,
) {
  const rows = page.locator(
    'tbody.ant-table-tbody tr.ant-table-row',
  );

  await expect(rows.first()).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  for (let index = 0; index < count; index++) {
    const checkbox = rows
      .nth(index)
      .locator(
        'td.ant-table-selection-column label.ant-checkbox-wrapper',
      );

    await expect(checkbox).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    await checkbox.click();
  }

  await confirmDeleteSelection(page);
}

/* NAMESPACE에 해당하는 행을 선택하고 삭제합니다. name이 있으면 해당 파드만, limit이 있으면 그 개수만큼만 삭제합니다. */
export async function deleteTableRowsByNamespace(
  page: Page,
  options?: {
    namespace?: string;
    name?: string | RegExp;
    limit?: number;
  },
) {
  const namespace =
    options?.namespace ?? getNamespace();
  const name = options?.name;
  const limit = options?.limit;
  const rows = namespaceTableRows(
    page,
    namespace,
    name,
  );

  const target = name
    ? `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 없습니다`
    : `네임스페이스 "${namespace}"에 해당하는 행이 없습니다`;

  await expect(
    rows.first(),
    target,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const count = await rows.count();
  const deleteCount = limit == null
    ? count
    : Math.min(count, limit);

  for (let index = 0; index < deleteCount; index++) {
    const checkbox = rows
      .nth(index)
      .locator(
        'td.ant-table-selection-column label.ant-checkbox-wrapper',
      );

    await expect(checkbox).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    await checkbox.click();
  }

  await confirmDeleteSelection(page);
}

/* NAMESPACE의 맨 위 파드 상세 화면으로 이동합니다. */
export async function openTopPodByNamespace(
  page: Page,
  namespace = getNamespace(),
) {
  const rows = namespaceTableRows(
    page,
    namespace,
  );

  await expect(
    rows.first(),
    `네임스페이스 "${namespace}"에 해당하는 파드가 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const podNameButton = rows
    .first()
    .getByRole('button')
    .first();

  await expect(podNameButton).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await podNameButton.click();

  await expect(
    page.getByRole('tab', {
      name: '터미널',
      exact: true,
    }),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

export async function downloadPodLog(
  page: Page,
  testInfo: TestInfo,
  container?: string,
) {
  await clickTab(
    page,
    '로그',
  );

  const downloadButton = page.getByRole(
    'button',
    {
      name: '로그 다운로드',
      exact: true,
    },
  );

  await expect(downloadButton).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const logPanel = page
    .getByRole('tabpanel')
    .filter({
      has: downloadButton,
    });

  const containerSelect = logPanel
    .locator('.ant-select')
    .first();
  const selected = containerSelect
    .locator('.ant-select-selection-item')
    .first();

  await expect(containerSelect).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const current =
    (await selected.count()) > 0
      ? (
        (await selected.getAttribute('title'))
        ?? (await selected.textContent())
        ?? ''
      ).trim()
      : '';

  if (current !== container) {
    await containerSelect.click();

    const dropdown = page
      .locator(
        '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
      )
      .last();

    await expect(dropdown).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    const options = dropdown.locator(
      '.ant-select-item-option',
    );
    const option = container
      ? options
        .filter({
          hasText: container,
        })
        .first()
      : options.first();

    await expect(option).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await option.click();

    await expect(selected).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    if (container) {
      await expect(selected).toHaveText(
        container,
        {
          timeout: UI_TIMEOUT,
        },
      );
    }
  }

  /* 컨테이너를 고르기 전에는 다운로드 버튼이 비활성입니다. */
  await expect(downloadButton).toBeEnabled({
    timeout: UI_TIMEOUT,
  });

  const downloadPromise = page.waitForEvent(
    'download',
    {
      timeout: UI_TIMEOUT,
    },
  );

  await downloadButton.click();

  const download = await downloadPromise;
  const filePath = reportArtifactPath(
    testInfo.file,
    download.suggestedFilename(),
  );

  await mkdir(dirname(filePath), {
    recursive: true,
  });

  await download.saveAs(filePath);

  console.log(`\n로그 저장: ${filePath}\n`);

  return filePath;
}

/* 파드 터미널 탭이 준비될 때까지 기다립니다. */
async function ensurePodTerminalReady(
  page: Page,
) {
  const terminalTab = page
    .getByRole('tab', {
      name: '터미널',
      exact: true,
    })
    .first();

  const selected =
    await terminalTab.getAttribute(
      'aria-selected',
    );

  if (selected !== 'true') {
    await terminalTab.click();

    await expect(
      page.getByText(/접속했습니다/),
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
  }

  const terminalInput = page.getByRole(
    'textbox',
    {
      name: 'Terminal input',
    },
  );

  await expect(terminalInput).toBeAttached({
    timeout: UI_TIMEOUT,
  });

  return terminalInput;
}

/* 터미널 출력이 더 이상 변하지 않을 때까지 기다립니다. */
async function waitForTerminalIdle(
  page: Page,
  idleMs = 1_000,
) {
  const rows = page
    .locator('.xterm-rows')
    .first();

  const deadline = Date.now() + UI_TIMEOUT;

  let previous: string | null = null;
  let stableSince = 0;

  while (Date.now() < deadline) {
    const current = (
      await rows.innerText()
    ).trim();

    if (current === previous) {
      if (Date.now() - stableSince >= idleMs) {
        return;
      }
    } else {
      previous = current;
      stableSince = Date.now();
    }

    await page.waitForTimeout(250);
  }
}

function terminalContains(
  text: string,
  match: string | RegExp,
) {
  return typeof match === 'string'
    ? text.includes(match)
    : match.test(text);
}

/* 터미널 출력에 기대 문자열이 나타날 때까지 폴링합니다. */
async function waitForTerminalOutput(
  page: Page,
  match: string | RegExp,
  timeout = 180_000,
) {
  const rows = page
    .locator('.xterm-rows')
    .first();
  const deadline = Date.now() + timeout;

  while (Date.now() < deadline) {
    const output = await rows.innerText();

    if (terminalContains(output, match)) {
      return;
    }

    await page.waitForTimeout(500);
  }

  throw new Error(
    `파드 터미널에서 기대 출력을 찾지 못했습니다 (기대: ${String(match)})`,
  );
}

/* 파드 터미널에서 명령을 실행합니다.
 * expectText 또는 retryUntil이 있으면 해당 출력이 보일 때까지 기다립니다.
 * retry: true(기본)이면 출력이 없을 때 같은 명령을 재입력합니다.
 * retry: false이면 1회만 실행하고 출력만 폴링합니다. (stress-ng 등 장시간 명령용) */
export async function runPodTerminalCommand(
  page: Page,
  command: string,
  expectText?: string | RegExp,
  options?: {
    retryUntil?: string | RegExp;
    retry?: boolean;
    timeout?: number;
  },
) {
  const terminalInput =
    await ensurePodTerminalReady(page);
  const rows = page.locator('.xterm-rows').first();

  const sendCommand = async () => {
    await page.locator('.xterm').first().click();
    await terminalInput.focus();
    await page.keyboard.type(command, {
      delay: 50,
    });
    await page.keyboard.press('Enter');
  };

  const waitCondition =
    options?.retryUntil ?? expectText;
  const shouldRetry = options?.retry ?? true;
  const timeout = options?.timeout ?? 180_000;

  if (!waitCondition) {
    await sendCommand();
    await waitForTerminalIdle(page);
    return;
  }

  if (!shouldRetry) {
    await sendCommand();
    await waitForTerminalOutput(
      page,
      waitCondition,
      timeout,
    );
    return;
  }

  const deadline = Date.now() + timeout;

  while (Date.now() < deadline) {
    await sendCommand();
    await waitForTerminalIdle(page);

    const output = await rows.innerText();

    if (terminalContains(output, waitCondition)) {
      if (
        expectText &&
        options?.retryUntil &&
        expectText !== options.retryUntil
      ) {
        await expect(rows).toContainText(expectText, {
          timeout: UI_TIMEOUT,
        });
      }

      return;
    }
  }

  throw new Error(
    `파드 터미널에서 기대 출력이 나타날 때까지 명령을 재시도하지 못했습니다: ${command} (기대: ${String(waitCondition)})`,
  );
}

/* 터미널 스크롤을 맨 위로 올립니다. xterm 재렌더 대비해 안정될 때까지 반복합니다. */
export async function scrollPodTerminalToTop(
  page: Page,
) {
  const viewport = page
    .locator('.xterm-viewport')
    .first();

  await expect(viewport).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const box = await viewport.boundingBox();

  if (box) {
    await page.mouse.move(
      box.x + box.width / 2,
      box.y + box.height / 2,
    );
  }

  for (
    let attempt = 0;
    attempt < 30;
    attempt++
  ) {
    await viewport.evaluate((element) => {
      element.scrollTop = 0;
    });

    await page.mouse.wheel(0, -2_000);
    await page.waitForTimeout(200);

    const scrollTop = await viewport.evaluate(
      (element) => element.scrollTop,
    );

    if (scrollTop > 0) {
      continue;
    }

    await page.waitForTimeout(400);

    const settled = await viewport.evaluate(
      (element) => element.scrollTop,
    );

    if (settled === 0) {
      return;
    }
  }
}
