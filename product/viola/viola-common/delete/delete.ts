import {
  expect,
  type Locator,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  clickMenuItem,
  openMenuGroup,
  runStep,
} from '../../../../common/utils/actions';

import {
  clickTab,
  confirmDeleteSelection,
  getClusterName,
  getNamespace,
  globToRegExp,
  reloadPage,
  searchByKeyword,
} from '../utils';

type DeleteScreen = {
  menu: string[];
  item: string;
  tab?: string;
  radio?: string;
  scope?: 'cluster';
  waitBeforeMs?: number;
  status?: string;
  deleteBy?: 'rowMenu' | 'cardMenu';
  matchBy?: 'text';
  nameContains?: boolean;
  waitAfterDeleteMs?: number;
};

/*
 *지우는 순서와 삭제 조건
 */
const deleteScreens: DeleteScreen[] = [
  /*
   * HPA, VPA보다 먼저 지웁니다.
   * 검색된 카드 오른쪽 위의 ... 에서 삭제합니다.
   */
  {
    menu: ['서비스 카탈로그'],
    item: '카탈로그 관리',
    tab: '카탈로그 허브',
    deleteBy: 'cardMenu',
  },
  /*
   * 설치 목록은 PV와 같이 행 오른쪽 메뉴에서 삭제합니다.
   * 확인 창이 닫혀도 행은 DELETING으로 남으므로,
   * 한 건 지운 뒤 10초 기다리고 새로고침한 다음 bqa-s를 다시 검색해 확인합니다.
   */
  {
    menu: ['서비스 카탈로그'],
    item: '카탈로그 관리',
    tab: '설치 목록',
    deleteBy: 'rowMenu',
    waitAfterDeleteMs: 10_000,
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '오토스케일러',
    tab: 'HPA',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '오토스케일러',
    tab: 'VPA',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '구성 관리',
    tab: '컨피그맵',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '구성 관리',
    tab: '시크릿',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '작업 관리',
    tab: 'Cron 작업',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '작업 관리',
    tab: '작업',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '디플로이먼트',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '데몬셋',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '스테이트풀셋',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '서비스 메시',
    tab: '게이트웨이',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '서비스 메시',
    tab: '가상 서비스',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '서비스 메시',
    tab: '트래픽 정책',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '서비스',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '인그레스',
  },
  {
    menu: ['워크플로우', '네트워크'],
    item: '네트워크 폴리시',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '롤 관리',
    tab: '롤 바인딩',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '클러스터 롤 관리',
    tab: '클러스터 롤 바인딩',
    scope: 'cluster',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '롤 관리',
    tab: '롤',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '클러스터 롤 관리',
    tab: '클러스터 롤',
    scope: 'cluster',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '서비스 어카운트 관리',
  },
  {
    menu: ['기본 설정', '클러스터 관리'],
    item: '백업',
  },
  {
    menu: ['기본 설정', '클러스터 관리'],
    item: '백업',
    radio: '스케줄',
    scope: 'cluster',
    matchBy: 'text',
  },
  {
    menu: ['기본 설정', '클러스터 관리'],
    item: '리소스 쿼터 설정',
  },
  {
    menu: ['기본 설정', '클러스터 관리'],
    item: '임계치 설정',
    matchBy: 'text',
  },
  {
    menu: ['워크플로우', '스토리지'],
    item: '볼륨 관리',
    tab: '퍼시스턴트 볼륨 클레임',
    nameContains: true,
  },
  {
    menu: ['워크플로우', '스토리지'],
    item: '볼륨 관리',
    tab: '퍼시스턴트 볼륨',
    scope: 'cluster',
    waitBeforeMs: 30_000,
    status: 'RELEASED',
    deleteBy: 'rowMenu',
  },
  /*
   * 컨트롤러 삭제 뒤 남은 잔여 파드만 지웁니다.
   * bqa-s 검색 결과에 RUNNING인 파드가 있을 때만 삭제합니다.
   */
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '파드',
    waitBeforeMs: 5_000,
    status: 'RUNNING',
  },
];

/*
 * S01에서 만든 bqa-s1 리소스만 지웁니다.
 * 디플로이먼트가 볼륨을 놓은 뒤에 PVC, PV를 지웁니다.
 */
const s01DeleteScreens: DeleteScreen[] = [
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '디플로이먼트',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '컨테이너 관리',
    tab: '파드',
    waitBeforeMs: 5_000,
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '롤 관리',
    tab: '롤 바인딩',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '클러스터 롤 관리',
    tab: '클러스터 롤 바인딩',
    scope: 'cluster',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '롤 관리',
    tab: '롤',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '클러스터 롤 관리',
    tab: '클러스터 롤',
    scope: 'cluster',
  },
  {
    menu: ['기본 설정', '보안 및 권한 관리'],
    item: '서비스 어카운트 관리',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '구성 관리',
    tab: '컨피그맵',
  },
  {
    menu: ['워크플로우', '워크로드'],
    item: '구성 관리',
    tab: '시크릿',
  },
  {
    menu: ['기본 설정', '클러스터 관리'],
    item: '리소스 쿼터 설정',
  },
  {
    menu: ['워크플로우', '스토리지'],
    item: '볼륨 관리',
    tab: '퍼시스턴트 볼륨 클레임',
    nameContains: true,
  },
  {
    menu: ['워크플로우', '스토리지'],
    item: '볼륨 관리',
    tab: '퍼시스턴트 볼륨',
    scope: 'cluster',
    waitBeforeMs: 30_000,
    status: 'RELEASED',
    deleteBy: 'rowMenu',
  },
];

const resourceKinds: Record<string, string> = {
  'HPA': 'HPA',
  'VPA': 'VPA',
  '컨피그맵': 'ConfigMap',
  '시크릿': 'Secret',
  'Cron 작업': 'CronJob',
  '작업': 'Job',
  '디플로이먼트': 'Deployment',
  '데몬셋': 'DaemonSet',
  '스테이트풀셋': 'StatefulSet',
  '파드': 'Pod',
  '게이트웨이': 'Gateway',
  '가상 서비스': 'VirtualService',
  '트래픽 정책': 'DestinationRule',
  '서비스': 'Service',
  '인그레스': 'Ingress',
  '네트워크 폴리시': 'NetworkPolicy',
  '롤 바인딩': 'RoleBinding',
  '클러스터 롤 바인딩': 'ClusterRoleBinding',
  '롤': 'Role',
  '클러스터 롤': 'ClusterRole',
  '서비스 어카운트 관리': 'ServiceAccount',
  '백업': 'Backup',
  '스케줄': 'BackupSchedule',
  '리소스 쿼터 설정': 'ResourceQuota',
  '임계치 설정': 'Threshold',
  '퍼시스턴트 볼륨 클레임': 'PersistentVolumeClaim',
  '퍼시스턴트 볼륨': 'PersistentVolume',
  '설치 목록': 'CatalogDeploy',
  '카탈로그 허브': 'CatalogHub',
};

function resourceKind(screen: DeleteScreen) {
  const key = screen.radio ?? screen.tab ?? screen.item;

  return resourceKinds[key] ?? key;
}

function deleteScreenLabel(
  screen: DeleteScreen,
) {
  if (screen.tab) {
    return `${screen.item} / ${screen.tab}`;
  }

  if (screen.radio) {
    return `${screen.item} / ${screen.radio}`;
  }

  return screen.item;
}

/* 화면별 DEL-xx 제목입니다. 집계는 이 29개 전부이고, 지울 대상이 없는 화면은 BLOCK 입니다. */
export function getDeleteStepTitles() {
  return deleteScreens.map((screen, index) => (
    `DEL-${String(index + 1).padStart(2, '0')} | ${deleteScreenLabel(screen)}`
  ));
}

const DELETE_RULE = '─'.repeat(110);

/* 리소스 삭제 화면을 도는 동안 결과를 모았다가 화면 블록으로 한 번에 남깁니다. */
let deleteScreenLines: string[] | undefined;

function emitDeleteLine(line: string) {
  if (deleteScreenLines) {
    deleteScreenLines.push(line);
    return;
  }

  console.log(line);
}

function formatDeleteClock(ms: number) {
  const seconds = Math.max(0, ms / 1000);

  if (seconds < 60) {
    return `${seconds.toFixed(1)}s`;
  }

  const minutes = Math.floor(seconds / 60);
  const rest = Math.round(seconds % 60);

  return `${minutes}m ${String(rest).padStart(2, '0')}s`;
}

function writeDeleteScreenBlock(
  index: number,
  total: number,
  title: string,
  lines: string[],
  outcome: 'PASS' | 'FAIL' | 'BLOCK',
  durationMs: number,
) {
  const separator = title.indexOf('|');
  const id = separator === -1
    ? title.trim()
    : title.slice(0, separator).trim();
  const name = separator === -1
    ? ''
    : title.slice(separator + 1).trim();
  const width = Math.max(2, String(total).length);
  const order = String(index).padStart(width, '0');
  const count = String(total).padStart(width, '0');
  const label = id && name
    ? `${id}  ${name}`
    : (id || name);
  const mark = outcome === 'PASS'
    ? '✅'
    : outcome === 'BLOCK'
      ? '⚠️'
      : '❌';
  const body = lines
    .map(line => `  ${line}`)
    .join('\n');

  console.log(
    `\n${DELETE_RULE}\n\n[${order}/${count}] ${label}\n\n${body}\n\n  ${mark} ${outcome}  ${formatDeleteClock(durationMs)}`,
  );
}

function logDeleteResult(
  kind: string,
  resourceName: string,
  error?: unknown,
  quiet = false,
) {
  if (!error) {
    if (!quiet) {
      emitDeleteLine(`[${kind}] ${resourceName} 삭제 완료`);
    }
    return;
  }

  const reason = error instanceof Error
    ? error.message
    : String(error);

  emitDeleteLine(`[${kind}] ${resourceName} 삭제 실패`);
  emitDeleteLine(`- 실패사유 : ${reason}`);
}

async function resourceNameOf(
  row: Locator,
  name: RegExp,
) {
  const button = row.getByRole('button', { name }).first();

  if (await button.count() > 0) {
    return (await button.innerText()).trim();
  }

  const line = (await row.innerText())
    .split('\n')
    .map(text => text.trim())
    .find(text => name.test(text));

  return line ?? '';
}

function resourceRows(
  page: Page,
  name: RegExp,
  namespace: string,
  clusterName: string,
  scope?: 'cluster',
  status?: string,
  matchBy?: 'text',
) {
  let rows = page
    .locator('tbody.ant-table-tbody tr.ant-table-row')
    .filter({
      visible: true,
    })
    .filter({
      has: page.locator('td').getByText(clusterName, {
        exact: true,
      }),
    });

  if (scope !== 'cluster') {
    rows = rows.filter({
      has: page.locator('td').getByText(namespace, {
        exact: true,
      }),
    });
  }

  if (status) {
    rows = rows.filter({
      has: page.locator('td').getByText(status, {
        exact: true,
      }),
    });
  }

  if (matchBy === 'text') {
    return rows.filter({
      hasText: name,
    });
  }

  return rows.filter({
    has: page.getByRole('button', {
      name,
    }),
  });
}

const TABLE_SETTLE_TIMEOUT = 100_000;

async function waitForTableSettled(page: Page) {
  const spinning = page.locator('.ant-spin-spinning');

  if (await spinning.count() > 0) {
    await expect(spinning.first()).toBeHidden({
      timeout: TABLE_SETTLE_TIMEOUT,
    });
  }
}

async function confirmRowDeleteDialog(page: Page) {
  const dialog = page.getByRole('dialog').last();

  await expect(dialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const confirmCheckbox = dialog
    .locator('label.ant-checkbox-wrapper')
    .filter({
      hasText: '확인했습니다',
    })
    .first();

  await expect(confirmCheckbox).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await confirmCheckbox.click();

  const confirmDelete = dialog.getByRole('button', {
    name: '삭제',
    exact: true,
  }).last();

  await expect(confirmDelete).toBeEnabled({
    timeout: UI_TIMEOUT,
  });
  await confirmDelete.click();
  await expect(page.getByText('확인했습니다')).toBeHidden({
    timeout: UI_TIMEOUT,
  });
}

async function deleteRowsByMenu(
  page: Page,
  name: RegExp,
  namespace: string,
  clusterName: string,
  kind: string,
  scope?: 'cluster',
  status?: string,
  matchBy?: 'text',
  waitAfterDeleteMs?: number,
  quiet = false,
) {
  let deleted = 0;

  while (true) {
    const row = resourceRows(
      page,
      name,
      namespace,
      clusterName,
      scope,
      status,
      matchBy,
    ).first();

    if (await row.count() === 0) {
      return deleted;
    }

    if (deleted >= 30) {
      throw new Error(
        `${kind}를 ${deleted}개 삭제했지만 같은 조건의 행이 계속 남아 있습니다`,
      );
    }

    const resourceName = await resourceNameOf(row, name);

    try {
      const trigger = row
        .locator('td')
        .last()
        .locator('button, .ant-dropdown-trigger')
        .first();

      await expect(trigger).toBeVisible({
        timeout: UI_TIMEOUT,
      });
      await trigger.click();

      const dropdown = page
        .locator('.ant-dropdown:not(.ant-dropdown-hidden)')
        .last();
      const menuDelete = dropdown.getByText('삭제', {
        exact: true,
      });

      await expect(menuDelete).toBeVisible({
        timeout: UI_TIMEOUT,
      });
      await menuDelete.click();
      await confirmRowDeleteDialog(page);
      await waitForTableSettled(page);
      logDeleteResult(kind, resourceName, undefined, quiet);
    } catch (error) {
      logDeleteResult(kind, resourceName, error);
      throw error;
    }

    deleted += 1;

    /*
     * 설치 목록은 삭제 직후 같은 목록에서 다시 지우지 않습니다.
     * 호출하는 쪽에서 대기, 새로고침, 재검색으로 삭제 여부를 확인합니다.
     */
    if (waitAfterDeleteMs) {
      return deleted;
    }
  }
}

async function deleteCardsByMenu(
  page: Page,
  name: RegExp,
  clusterName: string,
  kind: string,
  quiet = false,
) {
  const pattern = new RegExp(
    name.source.replace(/^\^/, '').replace(/\$$/, ''),
  );
  let deleted = 0;

  while (true) {
    const card = page
      .locator('.ant-card')
      .filter({
        visible: true,
        hasText: pattern,
      })
      .filter({
        hasText: clusterName,
      })
      .first();

    if (await card.count() === 0) {
      return deleted;
    }

    if (deleted >= 30) {
      throw new Error(
        `${kind}를 ${deleted}개 삭제했지만 같은 조건의 카드가 계속 남아 있습니다`,
      );
    }

    const resourceName = await resourceNameOf(card, name);

    try {
      const trigger = card.locator(
        '.ant-card-extra button.ant-dropdown-trigger',
      );

      await expect(trigger).toBeVisible({
        timeout: UI_TIMEOUT,
      });
      await trigger.click();

      /*
       * 카드 메뉴는 body로 뜨고, 화면에 다른 ant-dropdown이 남아 있으면
       * .last()가 그 메뉴가 아닙니다. data-menu-id로 열린 삭제 항목을 누릅니다.
       */
      const menuDelete = page
        .locator('.ant-dropdown-menu-item[data-menu-id="delete"]')
        .filter({
          visible: true,
        })
        .last();

      await expect(menuDelete).toBeVisible({
        timeout: UI_TIMEOUT,
      });
      await menuDelete.click();
      await confirmRowDeleteDialog(page);
      await waitForTableSettled(page);
      logDeleteResult(kind, resourceName, undefined, quiet);
    } catch (error) {
      logDeleteResult(kind, resourceName, error);
      throw error;
    }

    deleted += 1;
  }
}

async function deleteCurrentPage(
  page: Page,
  name: RegExp,
  namespace: string,
  clusterName: string,
  kind: string,
  scope?: 'cluster',
  status?: string,
  deleteBy?: 'rowMenu' | 'cardMenu',
  matchBy?: 'text',
  waitAfterDeleteMs?: number,
  quiet = false,
) {
  if (deleteBy === 'cardMenu') {
    return deleteCardsByMenu(
      page,
      name,
      clusterName,
      kind,
      quiet,
    );
  }

  if (deleteBy === 'rowMenu') {
    return deleteRowsByMenu(
      page,
      name,
      namespace,
      clusterName,
      kind,
      scope,
      status,
      matchBy,
      waitAfterDeleteMs,
      quiet,
    );
  }

  const rows = resourceRows(
    page,
    name,
    namespace,
    clusterName,
    scope,
    status,
    matchBy,
  );
  const count = await rows.count();

  if (count === 0) {
    return 0;
  }

  const resourceNames: string[] = [];

  for (let index = 0; index < count; index += 1) {
    resourceNames.push(
      await resourceNameOf(rows.nth(index), name),
    );
  }

  try {
    for (let index = 0; index < count; index += 1) {
      const checkbox = rows
        .nth(index)
        .locator('td.ant-table-selection-column label.ant-checkbox-wrapper');

      await expect(checkbox).toBeVisible({
        timeout: UI_TIMEOUT,
      });
      await checkbox.click();
    }

    await confirmDeleteSelection(page);
    await expect(page.getByText('확인했습니다')).toBeHidden({
      timeout: UI_TIMEOUT,
    });
  } catch (error) {
    for (const resourceName of resourceNames) {
      logDeleteResult(kind, resourceName, error);
    }
    throw error;
  }

  for (const resourceName of resourceNames) {
    logDeleteResult(kind, resourceName, undefined, quiet);
  }

  return count;
}

async function openDeleteScreen(
  page: Page,
  screen: DeleteScreen,
) {
  for (const group of screen.menu) {
    await openMenuGroup(page, group);
  }

  await clickMenuItem(page, screen.item);

  if (screen.tab) {
    await clickTab(page, screen.tab);
  }

  if (screen.radio) {
    const radio = page
      .getByRole('radio', {
        name: screen.radio,
        exact: true,
      })
      .first()
      .locator('xpath=ancestor::label[1]');

    await expect(radio).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await radio.click();
  }
}

async function deleteScreenResources(
  page: Page,
  screen: DeleteScreen,
  prefix: string,
  namespace: string,
  clusterName: string,
  quiet = false,
): Promise<number> {
  await openDeleteScreen(page, screen);

  if (screen.waitBeforeMs) {
    await page.waitForTimeout(screen.waitBeforeMs);
  }

  const name = globToRegExp(
    screen.nameContains
      ? `*${prefix}*`
      : `${prefix}*`,
  );
  let totalDeleted = 0;

  for (let round = 0; round < 15; round += 1) {
    await searchByKeyword(page, prefix);
    await waitForTableSettled(page);

    const deleted = await deleteCurrentPage(
      page,
      name,
      namespace,
      clusterName,
      resourceKind(screen),
      screen.scope,
      screen.status,
      screen.deleteBy,
      screen.matchBy,
      screen.waitAfterDeleteMs,
      quiet,
    );

    totalDeleted += deleted;

    if (deleted === 0) {
      if (screen.radio === '스케줄') {
        const leftover = page
          .locator('tbody.ant-table-tbody tr.ant-table-row')
          .filter({
            visible: true,
            hasText: prefix,
          })
          .filter({
            has: page.locator('td').getByText(clusterName, {
              exact: true,
            }),
          });

        if (await leftover.count() > 0) {
          throw new Error(
            `백업 스케줄 화면에 "${prefix}" 행이 남아 있는데 삭제 확인까지 진행하지 않았습니다`,
          );
        }
      }

      return totalDeleted;
    }

    /*
     * 설치 목록은 삭제 후 10초 기다린 뒤 새로고침하고,
     * 다음 반복에서 prefix(bqa-s)를 다시 검색해 행이 사라졌는지 확인합니다.
     */
    const waitMs = screen.waitAfterDeleteMs ?? 5_000;

    if (screen.waitAfterDeleteMs) {
      emitDeleteLine(
        `[${resourceKind(screen)}] 삭제 확인을 위해 ${waitMs / 1000}초 대기 후 새로고침하고 "${prefix}"를 다시 검색합니다`,
      );
    }

    await page.waitForTimeout(waitMs);
    await reloadPage(page);
    await openDeleteScreen(page, screen);
  }

  const scopeLabel = screen.scope === 'cluster'
    ? `클러스터 "${clusterName}"`
    : `클러스터 "${clusterName}", 네임스페이스 "${namespace}"`;

  throw new Error(
    `${screen.item}${screen.tab ? ` / ${screen.tab}` : ''}의 ${scopeLabel}에 "${prefix}" 리소스가 계속 남아 있습니다`,
  );
}

/*
 * bqa-s로 조회한 뒤 삭제하고, 새로고침 후 다시 조회해 남은 리소스가 없는지 확인합니다.
 * 네임스페이스 리소스는 CLUSTER_NAME과 NAMESPACE를 함께 보고,
 * PV와 클러스터 롤은 CLUSTER_NAME만 봅니다.
 */
export async function deleteBackupSchedule(
  page: Page,
  scheduleName: string,
) {
  const screen = deleteScreens.find((item) => item.radio === '스케줄');

  if (!screen) {
    throw new Error('백업 스케줄 삭제 화면 설정이 없습니다');
  }

  const quiet = true;

  await deleteScreenResources(
    page,
    screen,
    scheduleName,
    getNamespace(),
    getClusterName(),
    quiet,
  );
}

export async function deleteS01Resources(page: Page) {
  const prefix = 'bqa-s1';
  const namespace = getNamespace();
  const clusterName = getClusterName();

  for (const screen of s01DeleteScreens) {
    await deleteScreenResources(
      page,
      screen,
      prefix,
      namespace,
      clusterName,
    );
  }
}

export async function deleteBqaResources(
  page: Page,
  options?: {
    prefix?: string;
  },
) {
  const prefix = options?.prefix ?? 'bqa-s';
  const namespace = getNamespace();
  const clusterName = getClusterName();
  const stepTitles = getDeleteStepTitles();
  const total = stepTitles.length;

  for (const [index, screen] of deleteScreens.entries()) {
    const title = stepTitles[index];
    const started = Date.now();
    deleteScreenLines = [];

    try {
      const deleted = await deleteScreenResources(
        page,
        screen,
        prefix,
        namespace,
        clusterName,
      );
      const elapsed = Date.now() - started;
      const lines = deleteScreenLines ?? [];

      /*
       * 지운 화면만 runStep으로 PASS를 남깁니다.
       * 지울 대상이 없는 화면은 BLOCK이고, 집계에서 29개 중 나머지로 셉니다.
       */
      if (deleted > 0) {
        writeDeleteScreenBlock(
          index + 1,
          total,
          title,
          lines,
          'PASS',
          elapsed,
        );
        await runStep(title, async () => {});
      } else {
        writeDeleteScreenBlock(
          index + 1,
          total,
          title,
          ['- 삭제할 리소스 없음'],
          'BLOCK',
          elapsed,
        );
      }
    } catch (error) {
      const elapsed = Date.now() - started;
      const lines = [...(deleteScreenLines ?? [])];

      if (!lines.some(line => line.includes('삭제 실패'))) {
        const reason = error instanceof Error
          ? error.message
          : String(error);

        lines.push('삭제 실패');
        lines.push(`- 실패사유 : ${reason}`);
      }

      writeDeleteScreenBlock(
        index + 1,
        total,
        title,
        lines,
        'FAIL',
        elapsed,
      );
      await runStep(title, async () => {
        throw error;
      });
    } finally {
      deleteScreenLines = undefined;
    }
  }
}
