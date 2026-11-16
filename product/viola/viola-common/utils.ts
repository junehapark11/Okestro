import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  noteCreatedYaml,
} from '../../../common/logging/test-log';
import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  loadYamlText,
} from './yaml/yaml';

/*
 * 본문 상단의 탭을 클릭합니다.
 */
export async function clickTab(
  page: Page,
  tabName: string,
) {
  const tab = page
    .getByRole('tab', {
      name: tabName,
      exact: true,
    })
    .first();

  await expect(tab).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await tab.click();
}

/*
 * 목록 상단 검색창에 검색어를 입력하고 조회합니다.
 */
export async function searchByKeyword(
  page: Page,
  keyword: string,
) {
  const query = keyword.includes('*')
    ? keyword.slice(0, keyword.indexOf('*'))
    : keyword;

  const searchInput = page
    .getByPlaceholder(
      /항목 이름 또는 값을 입력해 주세요|검색어 이름 또는 값을 입력해 주세요/,
    )
    .filter({
      visible: true,
    })
    .first();

  await expect(searchInput).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await searchInput.fill(query);

  const searchButton = page.getByRole(
    'button',
    {
      name: '조회',
      exact: true,
    },
  ).filter({
    visible: true,
  });

  if (await searchButton.count() > 0) {
    await searchButton.first().click();
    return;
  }

  await searchInput.press('Enter');
}

/*
 * 현재 페이지를 새로고침합니다.
 * 크롬 새로고침과 같습니다.
 */
export async function reloadPage(
  page: Page,
) {
  await page.reload({
    timeout: UI_TIMEOUT,
    waitUntil: 'domcontentloaded',
  });

  await expect(
    page.getByRole('menuitem').first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

export function globToRegExp(
  glob: string,
) {
  const escaped = glob.replace(
    /[.+^${}()|[\]\\]/g,
    '\\$&',
  );

  return new RegExp(
    `^${escaped.replaceAll('*', '.*')}$`,
  );
}

function tableNamePattern(
  name: string | RegExp,
) {
  if (typeof name === 'string' && name.includes('*')) {
    return globToRegExp(name);
  }

  return name;
}

function tableRows(
  page: Page,
  name?: string | RegExp,
  namespace?: string,
) {
  let rows = page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      visible: true,
    });

  if (namespace) {
    rows = rows.filter({
      has: page.locator('td').getByText(namespace, {
        exact: true,
      }),
    });
  }

  if (name === undefined || name === '*') {
    return rows;
  }

  const pattern = tableNamePattern(name);

  return rows.filter({
    has: page.getByRole('button', {
      name: pattern,
    }),
  });
}

function tableNameButton(
  page: Page,
  name: string | RegExp,
  namespace?: string,
) {
  const pattern = tableNamePattern(name);

  return tableRows(
    page,
    name,
    namespace,
  ).getByRole('button', {
    name: pattern,
  });
}

/* 현재 테이블에 보이는 행의 이름(첫 번째 버튼)을 모두 읽습니다. */
export async function listTableNames(
  page: Page,
  name?: string | RegExp,
  namespace?: string,
) {
  const rows = tableRows(
    page,
    name,
    namespace,
  );

  await expect(
    rows.first(),
    '테이블에 해당하는 행이 없습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const count = await rows.count();
  const names: string[] = [];

  for (let index = 0; index < count; index++) {
    const text = (
      await rows
        .nth(index)
        .getByRole('button')
        .first()
        .innerText()
    ).trim();

    if (text) {
      names.push(text);
    }
  }

  return names;
}

async function clickNthTableName(
  page: Page,
  index: number,
  name?: string | RegExp,
  namespace?: string,
) {
  const control = tableRows(
    page,
    name,
    namespace,
  )
    .nth(index)
    .getByRole('button')
    .first();

  await expect(control).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await control.scrollIntoViewIfNeeded();
  await control.click();
}

async function returnToTableList(
  page: Page,
) {
  await page.goBack({
    waitUntil: 'domcontentloaded',
  });
  await expect(
    tableRows(page).first(),
    '목록 화면으로 돌아오지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
}

/*
 * 테이블에서 이름과 맞는 행의 링크(버튼)를 클릭합니다.
 *
 * `*-net-st-*`처럼 * 와일드카드를 쓸 수 있습니다.
 * name을 생략하거나 `*`이면 현재 목록의 모든 행을 대상으로 합니다.
 * which가 `last`이면 맞는 행 중 맨 아래를 클릭합니다.
 * which가 `all`이면 목록에서 이름을 읽은 뒤 각 리소스를 열고,
 * afterEach가 있으면 실행한 다음 목록으로 돌아갑니다.
 * namespace를 주면 namespaceTableRows와 같이 해당 네임스페이스 행만 고릅니다.
 */
export async function clickTableName(
  page: Page,
  name: string | RegExp = '*',
  which: 'first' | 'last' | 'all' = 'first',
  afterEach?: (
    name: string,
    index: number,
  ) => Promise<void>,
  namespace?: string,
) {
  if (which === 'all') {
    const names = await listTableNames(
      page,
      name,
      namespace,
    );

    for (let index = 0; index < names.length; index++) {
      await clickNthTableName(
        page,
        index,
        name,
        namespace,
      );
      await afterEach?.(
        names[index],
        index,
      );

      if (index < names.length - 1) {
        await returnToTableList(page);
      }
    }

    return names;
  }

  const buttons = tableNameButton(
    page,
    name,
    namespace,
  );
  const control = which === 'last'
    ? buttons.last()
    : buttons.first();

  await expect(control).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await control.scrollIntoViewIfNeeded();

  const clickedName = (
    await control.innerText()
  ).trim();

  await control.click();

  await afterEach?.(
    clickedName,
    0,
  );

  return [clickedName];
}

function violaClusterSelectionModal(page: Page) {
  return page
    .getByRole('dialog')
    .filter({
      has: page.getByRole('heading', {
        name: '클러스터 선택',
        exact: true,
      }),
    })
    .last();
}

/*
 * 대시보드 진입 시 뜨는 중앙 모달(체크 후 [선택])에서 CLUSTER_NAME을 고릅니다.
 * 모달이 없으면 false, 처리했으면 true.
 */
async function selectViolaClusterFromModal(
  page: Page,
  clusterName: string,
): Promise<boolean> {
  const modal = violaClusterSelectionModal(page);

  if (!await modal.isVisible().catch(() => false)) {
    return false;
  }

  const search = modal
    .getByPlaceholder(
      /항목 이름 또는 값을 입력해 주세요/,
    )
    .first();

  await expect(search).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await search.fill(clusterName);

  const clusterRow = modal
    .getByRole('button', {
      name: clusterName,
      exact: true,
    })
    .or(
      modal.getByText(clusterName, {
        exact: true,
      }),
    )
    .first();

  await expect(
    clusterRow,
    `클러스터 선택 모달에 "${clusterName}" 클러스터가 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await clusterRow.click();

  const confirm = modal.getByRole('button', {
    name: '선택',
    exact: true,
  });

  await expect(confirm).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirm.click();
  await expect(modal).toBeHidden({
    timeout: UI_TIMEOUT,
  });

  return true;
}

/* 우측 상단 클러스터 선택(popover) 또는 중앙 모달에서 CLUSTER_NAME을 선택하고 적용합니다. */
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

  if ((await currentCluster.innerText()).trim() === clusterName) {
    return;
  }

  if (await selectViolaClusterFromModal(page, clusterName)) {
    await expect(currentCluster).toHaveText(clusterName, {
      timeout: UI_TIMEOUT,
    });
    return;
  }

  await navigator.click({
    timeout: UI_TIMEOUT,
  });

  if (await selectViolaClusterFromModal(page, clusterName)) {
    await expect(currentCluster).toHaveText(clusterName, {
      timeout: UI_TIMEOUT,
    });
    return;
  }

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
  matchBy?: 'text',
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

  if (pattern && matchBy === 'text') {
    rows = rows.filter({
      has: typeof pattern === 'string'
        ? page.locator('td').getByText(pattern, {
          exact: true,
        })
        : page.locator('td').getByText(pattern),
    });
  } else if (pattern) {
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
  const rows = () => {
    let matched = namespaceTableRows(
      page,
      namespace,
      name,
    );

    if (resolvedStatus) {
      matched = matched.filter({
        hasText: resolvedStatus,
      });
    }

    return matched;
  };

  const retryIfNotRunning = String(resolvedStatus).toUpperCase() === 'RUNNING';

  const refreshAndSearch = async () => {
    await reloadPage(page);

    if (typeof name === 'string') {
      await searchByKeyword(page, name);
    }
  };

  if (count === undefined && range === undefined) {
    const target = resolvedStatus
      ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 없습니다`
      : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 없습니다`;

    try {
      await expect(
        rows().first(),
        target,
      ).toBeVisible({
        timeout: retryIfNotRunning ? 10_000 : UI_TIMEOUT,
      });
    } catch (error) {
      if (!retryIfNotRunning) {
        throw error;
      }

      await refreshAndSearch();
      await expect(
        rows().first(),
        target,
      ).toBeVisible({
        timeout: UI_TIMEOUT,
      });
    }
    return;
  }

  if (range) {
    const [min, max] = range;
    const target = resolvedStatus
      ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 ${min}~${max}개가 아닙니다`
      : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 ${min}~${max}개가 아닙니다`;

    const assertRange = (timeout: number) => expect(async () => {
      const actual = await rows().count();

      expect(
        actual,
        target,
      ).toBeGreaterThanOrEqual(min);
      expect(
        actual,
        target,
      ).toBeLessThanOrEqual(max);
    }).toPass({
      timeout,
    });

    try {
      await assertRange(retryIfNotRunning ? 5_000 : UI_TIMEOUT);
    } catch (error) {
      if (!retryIfNotRunning) {
        throw error;
      }

      await refreshAndSearch();
      await assertRange(UI_TIMEOUT);
    }
    return;
  }

  if (count === undefined) {
    return;
  }

  const target = resolvedStatus
    ? `네임스페이스 "${namespace}", 이름 "${String(name)}", 상태 "${String(resolvedStatus)}"에 해당하는 행이 ${count}개가 아닙니다`
    : `네임스페이스 "${namespace}", 이름 "${String(name)}"에 해당하는 행이 ${count}개가 아닙니다`;

  try {
    await expect(
      rows(),
      target,
    ).toHaveCount(count, {
      timeout: retryIfNotRunning ? 5_000 : UI_TIMEOUT,
    });
  } catch (error) {
    if (!retryIfNotRunning) {
      throw error;
    }

    await refreshAndSearch();
    await expect(
      rows(),
      target,
    ).toHaveCount(count, {
      timeout: UI_TIMEOUT,
    });
  }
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
  timeout = UI_TIMEOUT,
) {
  const rows = tableRowsByName(
    page,
    name,
  );

  await expect(
    rows.first(),
    `이름 "${String(name)}"에 해당하는 볼륨이 없습니다`,
  ).toBeVisible({
    timeout,
  });

  const count = await rows.count();
  const boundRows = rows.filter({
    hasText: 'BOUND',
  });

  await expect(
    boundRows,
    `이름 "${String(name)}"에 해당하는 행 ${count}개가 모두 Bound가 아닙니다`,
  ).toHaveCount(count, {
    timeout,
  });
}

/* 삭제 확인 팝업에서 확인 후 삭제를 확정합니다. */
export async function confirmDeleteSelection(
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
    matchBy?: 'text';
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
    options?.matchBy,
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

async function podTerminalDisconnected(
  page: Page,
) {
  const banner = page.getByText('비정상적으로 종료되었습니다');

  return banner.first().isVisible().catch(() => false);
}

/* 끊긴 파드 터미널을 다시 붙입니다. */
async function reconnectPodTerminal(
  page: Page,
) {
  const terminalTab = page
    .getByRole('tab', {
      name: '터미널',
      exact: true,
    })
    .first();

  await terminalTab.click();

  const reconnect = page
    .getByRole('button', {
      name: /다시 연결|재연결/,
    })
    .filter({
      visible: true,
    });

  if (await reconnect.count() > 0) {
    await reconnect.first().click();
  }

  const rows = page.locator('.xterm-rows').first();
  const deadline = Date.now() + UI_TIMEOUT;

  while (Date.now() < deadline) {
    const connected = await page
      .getByText(/접속했습니다/)
      .first()
      .isVisible()
      .catch(() => false);
    const text = (await rows.innerText()).trimEnd();

    if (connected || /[#$>]\s*$/.test(text)) {
      await waitForShellPrompt(page);
      return;
    }

    await page.waitForTimeout(250);
  }

  throw new Error('파드 터미널에 다시 연결하지 못했습니다');
}

/*
 * xterm은 보이는 줄만 DOM에 그리므로, 위로 스크롤된 상태에서는 프롬프트가 안 보입니다.
 * 프롬프트를 읽기 전에 항상 맨 아래로 내립니다.
 */
async function scrollPodTerminalToBottom(
  page: Page,
) {
  await page
    .locator('.xterm-viewport')
    .first()
    .evaluate((element) => {
      element.scrollTop = element.scrollHeight;
    })
    .catch(() => undefined);
}

async function terminalEndsWithPrompt(
  page: Page,
) {
  await scrollPodTerminalToBottom(page);

  const text = (
    await page.locator('.xterm-rows').first().innerText()
  ).trimEnd();

  return /[#$>]\s*$/.test(text);
}

/* 셸 프롬프트가 맨 아래에 올 때까지 기다립니다. */
async function waitForShellPrompt(
  page: Page,
) {
  const deadline = Date.now() + UI_TIMEOUT;

  while (Date.now() < deadline) {
    if (await terminalEndsWithPrompt(page)) {
      return;
    }

    await page.waitForTimeout(250);
  }

  throw new Error('파드 터미널 프롬프트를 기다리지 못했습니다');
}

/* 명령 입력 후 출력이 멈추고 프롬프트가 다시 나올 때까지 기다립니다. */
async function waitForCommandFinished(
  page: Page,
) {
  await page.waitForTimeout(300);
  await waitForTerminalIdle(page, 500);
  await waitForShellPrompt(page);
}

/* 파드 터미널 탭이 준비될 때까지 기다립니다. */
async function ensurePodTerminalReady(
  page: Page,
) {
  if (await podTerminalDisconnected(page)) {
    try {
      await waitForShellPrompt(page);
    } catch {
      await reconnectPodTerminal(page);
    }
  }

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
    await waitForShellPrompt(page);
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

const POD_TERMINAL_RETRY_LIMIT = 5;

/* 파드 터미널에서 명령을 실행합니다.
 * expectText 또는 retryUntil이 있으면 해당 출력이 보일 때까지 기다립니다.
 * retry: true(기본)이면 출력이 없을 때 같은 명령을 최대 5회 재입력합니다.
 * 5회에도 기대 출력이 없으면 예외를 던져 runStep soft fail 후 다음 단계로 넘어갑니다.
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
    try {
      await waitForShellPrompt(page);
    } catch (error) {
      if (!(await podTerminalDisconnected(page))) {
        throw error;
      }

      await reconnectPodTerminal(page);
    }

    await page.locator('.xterm').first().click();
    await terminalInput.focus();
    await page.keyboard.press('Control+C');
    await waitForShellPrompt(page);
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
    for (let attempt = 0; attempt < 3; attempt += 1) {
      try {
        await sendCommand();
        await waitForCommandFinished(page);
        return;
      } catch (error) {
        if (attempt === 2) {
          throw error;
        }

        await reconnectPodTerminal(page);
      }
    }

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

  for (
    let attempt = 1;
    attempt <= POD_TERMINAL_RETRY_LIMIT;
    attempt += 1
  ) {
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
    `파드 터미널에서 기대 출력이 나타날 때까지 명령을 ${POD_TERMINAL_RETRY_LIMIT}회 재시도하지 못했습니다: ${command} (기대: ${String(waitCondition)})`,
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

export function getClusterName() {
  const clusterName = process.env.CLUSTER_NAME?.trim();

  if (!clusterName) {
    throw new Error(
      '.env 파일에 CLUSTER_NAME 값을 설정해주세요',
    );
  }

  return clusterName;
}

/* YAML 탭의 에디터를 내립니다. delta는 픽셀입니다. */
export async function scrollYamlEditor(
  page: Page,
  delta = 680,
) {
  const editor = page
    .locator('#editor')
    .or(page.locator('.monaco-editor'))
    .first();

  await expect(
    editor,
    'YAML 에디터를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const moved = await editor.evaluate(
    (root, amount) => {
      const scroller = root.querySelector(
        '.monaco-scrollable-element',
      );

      if (scroller instanceof HTMLElement) {
        scroller.scrollTop += amount;
        return true;
      }

      return false;
    },
    delta,
  );

  if (!moved) {
    throw new Error('YAML 에디터를 스크롤하지 못했습니다');
  }
}

export async function fillYamlEditor(
  page: Page,
  yaml: string,
) {
  const editor = page.locator('.monaco-editor').first();

  await expect(editor).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const filled = await page.evaluate(value => {
    const monaco = (
      window as Window & {
        monaco?: {
          editor: {
            getEditors?: () => {
              getDomNode?: () => HTMLElement | null;
              getModel?: () => {
                setValue: (next: string) => void;
              } | null;
              setValue: (next: string) => void;
            }[];
            getModels: () => {
              setValue: (next: string) => void;
            }[];
          };
        };
      }
    ).monaco;

    const visible = monaco?.editor.getEditors?.().find(item => {
      const node = item.getDomNode?.();

      return Boolean(node?.offsetParent);
    });

    if (visible) {
      visible.getModel?.()?.setValue(value);
      visible.setValue(value);
      return true;
    }

    const model = monaco?.editor.getModels?.()[0];

    if (model) {
      model.setValue(value);
      return true;
    }

    return false;
  }, yaml);

  if (filled) {
    return;
  }

  await editor.click();

  const modifier = process.platform === 'darwin'
    ? 'Meta'
    : 'Control';

  await page.keyboard.press(`${modifier}+A`);
  await page.keyboard.press('Backspace');

  try {
    await page.context().grantPermissions([
      'clipboard-read',
      'clipboard-write',
    ]);
  } catch {
    /*
     * 권한 부여가 안 되면 아래 클립보드 붙여넣기를 시도합니다.
     */
  }

  await page.evaluate(async text => {
    await navigator.clipboard.writeText(text);
  }, yaml);
  await page.keyboard.press(`${modifier}+V`);
}

/*
 * 열린 ant-select 목록에서 옵션이 나타날 때까지 아래로 내립니다.
 * 목록이 가상 스크롤이라 화면 밖 옵션은 DOM에 없으므로, 맨 위부터 한 화면씩 내리며 찾습니다.
 * 끝까지 내려도 없으면 그대로 돌아가고, 호출한 쪽의 expect가 실패를 알립니다.
 */
export async function revealSelectOption(
  dropdown: Locator,
  option: Locator,
) {
  await expect(
    dropdown,
    '선택 목록이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  if (await option.isVisible()) {
    return;
  }

  const holder = dropdown
    .locator('.rc-virtual-list-holder')
    .first();

  if (await holder.count() === 0) {
    return;
  }

  await holder.evaluate((element) => {
    element.scrollTop = 0;
  });
  await dropdown.page().waitForTimeout(150);

  for (let step = 0; step < 100; step += 1) {
    if (await option.isVisible()) {
      return;
    }

    const moved = await holder.evaluate((element) => {
      const before = element.scrollTop;

      element.scrollTop += Math.max(element.clientHeight - 32, 32);
      return element.scrollTop !== before;
    });

    if (!moved) {
      return;
    }

    await dropdown.page().waitForTimeout(150);
  }
}

async function selectFormCluster(
  page: Page,
  clusterName: string,
) {
  const clusterSelect = page
    .getByText('클러스터', {
      exact: true,
    })
    .last()
    .locator(
      'xpath=following::div[contains(@class,"ant-form-item-control")][1]',
    )
    .locator('.ant-select')
    .first();

  await expect(
    clusterSelect,
    '클러스터 선택 상자를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const selected = clusterSelect
    .locator('.ant-select-selection-item')
    .first();
  const current = (
    (await selected.textContent()) ?? ''
  ).trim();

  if (current === clusterName) {
    return;
  }

  await clusterSelect
    .locator('.ant-select-selector')
    .click({
      force: true,
    });

  const dropdown = page.locator(
    '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
  ).last();

  await expect(
    dropdown,
    '클러스터 드롭다운이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const option = dropdown
    .locator('.ant-select-item-option')
    .filter({
      hasText: new RegExp(
        `^${clusterName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`,
      ),
    })
    .first();

  await revealSelectOption(dropdown, option);

  await expect(
    option,
    `클러스터 "${clusterName}" 옵션을 찾지 못했습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  await expect(
    dropdown,
    '클러스터 드롭다운이 닫히지 않았습니다',
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  await expect(selected).toHaveText(clusterName, {
    timeout: UI_TIMEOUT,
  });
}

/*
 * 탭까지 들어온 목록에서 생성을 누르고 yaml/sX 매니페스트를 고급 모드로 적용합니다.
 * file은 yaml 폴더 기준 경로입니다. 예: s01/configmap.yaml
 */
export async function createResourceFromYaml(
  page: Page,
  file: string,
  options?: {
    vars?: Record<string, string>;
    createTitle?: string;
    selectCluster?: boolean;
    clusterName?: string;
    directYaml?: boolean;
  },
) {
  const yaml = loadYamlText(file, options?.vars);
  const listCreate = page
    .getByRole('button', {
      name: /생성/,
    })
    .filter({
      hasText: '생성',
    })
    .first();

  await expect(listCreate).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await listCreate.click();

  if (options?.createTitle) {
    await expect(
      page.getByText(options.createTitle).last(),
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });
  }

  if (!options?.directYaml) {
    const advancedMode = page
      .getByText('고급 모드', {
        exact: true,
      })
      .first();

    await expect(advancedMode).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await advancedMode.click();
  }

  await expect(
    page.locator('.monaco-editor').first(),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  if (options?.selectCluster) {
    await selectFormCluster(
      page,
      options.clusterName ?? getClusterName(),
    );
  }

  await fillYamlEditor(page, yaml);

  const validate = page.getByRole(
    'button',
    {
      name: 'YAML 유효성 검사',
      exact: true,
    },
  );

  await expect(validate).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await validate.click();

  await expect(
    page.getByText(
      /The requested YAML can be created|생성할 수 있습니다/,
    ),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const footerCreate = page
    .locator('.footer-group')
    .getByRole('button', {
      name: '생성',
      exact: true,
    });

  await expect(footerCreate).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await footerCreate.click();

  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: '알림',
    })
    .last();

  await expect(confirmDialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const confirmCreate = confirmDialog.getByRole(
    'button',
    {
      name: '확인',
      exact: true,
    },
  );

  await expect(confirmCreate).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirmCreate.click();

  await expect(confirmDialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  noteCreatedYaml(yaml);

  if (options?.createTitle) {
    await expect(
      page.getByText(options.createTitle, {
        exact: true,
      }).last(),
    ).toBeHidden({
      timeout: UI_TIMEOUT,
    });
  }
}
