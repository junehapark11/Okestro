import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
} from '../../../common/utils/actions';

import {
  getNamespace,
  globToRegExp,
} from './utils';

const HPA_TRUE_TYPES = [
  'AbleToScale',
  'ScalingActive',
] as const;

function scaleStatusRow(
  page: Page,
  type: string,
) {
  return page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page
        .locator('td.ant-table-cell')
        .getByText(type, {
          exact: true,
        }),
    })
    .first();
}

async function expectScaleTypesTrue(
  page: Page,
  types: readonly string[],
) {
  for (const type of types) {
    const row = scaleStatusRow(
      page,
      type,
    );

    await expect(
      row,
      `유형 "${type}" 행이 없습니다`,
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    await expect(
      row.locator('span.ant-tag'),
      `유형 "${type}" 상태가 TRUE가 아닙니다`,
    ).toHaveText(
      /^TRUE$/i,
      {
        timeout: UI_TIMEOUT,
      },
    );
  }
}

/* HPA 상태 정보에서 AbleToScale, ScalingActive가 TRUE인지 확인합니다. */
export async function expectHpaScaleStatusTrue(
  page: Page,
) {
  await expectScaleTypesTrue(
    page,
    HPA_TRUE_TYPES,
  );
}

/* VPA 상태 정보에서 RecommendationProvided가 TRUE인지 확인합니다. */
export async function expectRecommendationProvidedTrue(
  page: Page,
) {
  await expectScaleTypesTrue(
    page,
    ['RecommendationProvided'],
  );
}

function toNamePattern(
  name: string | RegExp,
) {
  if (typeof name === 'string' && name.includes('*')) {
    return globToRegExp(name);
  }

  return name;
}

function parseResourceValue(
  text: string,
) {
  const normalized = text
    .replaceAll(',', '')
    .replaceAll(/\s/g, '');

  if (!normalized || normalized === '-') {
    return 0;
  }

  const match = normalized.match(/^(-?\d*\.?\d+)/);

  if (!match) {
    return 0;
  }

  return Number(match[1]);
}

async function readResourceValue(
  row: ReturnType<Page['locator']>,
  selector: string,
) {
  const cell = row
    .locator(selector)
    .first();

  if (await cell.count() === 0) {
    return 0;
  }

  return parseResourceValue(
    (await cell.getAttribute('title'))
    ?? '',
  );
}

async function readRowPeakResource(
  row: ReturnType<Page['locator']>,
) {
  const cpu = await readResourceValue(
    row,
    'td[title*="mCore"]',
  );
  const memory = await readResourceValue(
    row,
    'td[title*="MiB"], td[title*="GiB"], td[title*="KiB"], td[title*="Mi"]',
  );

  return Math.max(cpu, memory);
}

/* 이름에 맞는 행 중 CPU·메모리 사용량이 가장 큰 파드를 클릭합니다. */
export async function clickTableNameWithCpu(
  page: Page,
  name: string | RegExp,
) {
  const pattern = toNamePattern(name);
  const rows = page
    .locator(
      'tbody.ant-table-tbody tr.ant-table-row',
    )
    .filter({
      has: page.getByRole('button', {
        name: pattern,
      }),
    });

  await expect(
    rows.first(),
    `이름 "${String(name)}"에 해당하는 행이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  let targetRow = rows.first();

  await expect(async () => {
    const count = await rows.count();
    let bestPeak = -1;

    for (let index = 0; index < count; index++) {
      const row = rows.nth(index);
      const peak = await readRowPeakResource(row);

      if (peak > bestPeak) {
        bestPeak = peak;
        targetRow = row;
      }
    }

    expect(
      count,
      `이름 "${String(name)}"에 해당하는 행이 없습니다`,
    ).toBeGreaterThan(0);
  }).toPass({
    timeout: UI_TIMEOUT,
  });

  const control = targetRow
    .getByRole('button', {
      name: pattern,
    })
    .first();

  await expect(control).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await control.scrollIntoViewIfNeeded();
  await control.click();
}

export function getClusterName() {
  const clusterName = process.env.CLUSTER_NAME;

  if (!clusterName) {
    throw new Error(
      '.env 파일에 CLUSTER_NAME 값을 설정해주세요',
    );
  }

  return clusterName;
}

function dashboardClusterTab(
  page: Page,
  clusterName: string,
) {
  return page
    .getByRole('tab', {
      name: clusterName,
      exact: true,
    })
    .first();
}

async function scrollDashboardOnce(
  page: Page,
) {
  const panel = page
    .getByRole('tabpanel')
    .first();

  await expect(panel).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await panel.hover();
  await page.mouse.wheel(0, 1300);
}

/*
 * 대시보드에서 CLUSTER_NAME 탭이 선택돼 있는지 확인합니다.
 * 아니면 해당 클러스터를 선택하고, 이미 맞으면 화면을 한 번 내립니다.
 */
export async function selectDashboardClusterOrScroll(
  page: Page,
  clusterName = getClusterName(),
) {
  const clusterTab = dashboardClusterTab(
    page,
    clusterName,
  );

  await expect(
    clusterTab,
    `대시보드에 클러스터 "${clusterName}" 탭이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const selected = await clusterTab.getAttribute(
    'aria-selected',
  );

  if (selected === 'true') {
    await scrollDashboardOnce(page);
    return;
  }

  await clusterTab.click();
  await expect(
    clusterTab,
    `클러스터 "${clusterName}" 탭이 선택되지 않았습니다`,
  ).toHaveAttribute(
    'aria-selected',
    'true',
    {
      timeout: UI_TIMEOUT,
    },
  );
}

/*
 * 대시보드 네임스페이스별 리소스 현황에서
 * .env NAMESPACE 값을 드롭다운으로 선택합니다.
 */
export async function selectDashboardNamespace(
  page: Page,
  namespace = getNamespace(),
) {
  const section = page
    .locator('.section-wrap.namespace')
    .first();

  await expect(
    section,
    '네임스페이스별 리소스 현황 영역이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await section.scrollIntoViewIfNeeded();

  const select = section
    .locator('.ant-select')
    .first();
  const selected = select
    .locator('.ant-select-selection-item')
    .first();

  await expect(
    select,
    '네임스페이스 드롭다운이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const current = (
    (await selected.getAttribute('title'))
    ?? (await selected.textContent())
    ?? ''
  ).trim();

  if (current === namespace) {
    return;
  }

  await select
    .locator('.ant-select-selector')
    .click();

  const dropdown = page
    .locator(
      '.ant-select-dropdown:not(.ant-select-dropdown-hidden)',
    )
    .last();

  await expect(
    dropdown,
    '네임스페이스 드롭다운이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const option = dropdown
    .locator('.ant-select-item-option')
    .filter({
      has: page.getByText(
        namespace,
        {
          exact: true,
        },
      ),
    })
    .first();

  await expect(
    option,
    `네임스페이스 "${namespace}" 옵션이 보이지 않습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  await expect(
    selected,
    `네임스페이스 "${namespace}"가 선택되지 않았습니다`,
  ).toHaveAttribute(
    'title',
    namespace,
    {
      timeout: UI_TIMEOUT,
    },
  );
}

/* 사이드바 알림 메뉴를 클릭하고 알림 팝오버가 열릴 때까지 기다립니다. */
export async function openNotification(
  page: Page,
) {
  const menu = page.getByRole('menuitem', {
    name: /알림/,
  });

  await expect(
    menu,
    '알림 메뉴를 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await menu.scrollIntoViewIfNeeded();
  await menu.click();

  await expect(
    page.getByRole('tab', {
      name: '읽지 않음',
      exact: true,
    }),
    '알림 팝오버가 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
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

/* 디플로이먼트 상세에서 수정으로 들어가
 * 현재 YAML의 spec.replicas 값을 읽고 +1 한 뒤 저장합니다.
 */
export async function editDeploymentReplicas(
  page: Page,
) {
  const headerEdit = page
    .locator('.panel-header')
    .getByRole('button', {
      name: '수정',
      exact: true,
    });

  await expect(
    headerEdit,
    '상세 화면의 수정 버튼을 찾지 못했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  await headerEdit.click();

  const validate = page.getByRole('button', {
    name: 'YAML 유효성 검사',
    exact: true,
  });

  await expect(
    validate,
    '디플로이먼트 수정 화면이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const editor = page
    .locator('.monaco-editor')
    .first();

  await expect(editor).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  let from = 0;
  let to = 0;

  try {
    await expect(async () => {
      const result = await page.evaluate(() => {
        const monaco = (
          window as Window & {
            monaco?: {
              editor: {
                getEditors?: () => {
                  getDomNode?: () => HTMLElement | null;
                  getValue?: () => string;
                  setValue?: (next: string) => void;
                  getScrollHeight?: () => number;
                  setScrollTop?: (next: number) => void;
                  getModel?: () => {
                    getValue: () => string;
                    setValue: (next: string) => void;
                  } | null;
                }[];

                getModels?: () => {
                  getValue: () => string;
                  setValue: (next: string) => void;
                }[];
              };
            };
          }
        ).monaco;

        const replaceRootSpecReplicas = (
          yaml: string,
        ) => {
          const lines = yaml.split(/\r?\n/);

          let inRootSpec = false;
          let rootIndent = -1;

          for (
            let index = 0;
            index < lines.length;
            index++
          ) {
            const line = lines[index];

            const indent = (
              line.match(/^(\s*)/)?.[1]
              ?? ''
            ).length;

            const trimmed = line.trim();

            if (trimmed === 'spec:') {
              if (indent <= 2) {
                inRootSpec = true;
                rootIndent = indent;
              }

              continue;
            }

            if (
              inRootSpec
              && trimmed !== ''
              && indent <= rootIndent
            ) {
              inRootSpec = false;
            }

            if (
              !inRootSpec
              || indent <= rootIndent
            ) {
              continue;
            }

            /*
             * Deployment의 root spec 안에서만 찾고
             * template.spec 아래 replicas를 잘못 찾지 않도록
             * template 진입 전까지만 탐색
             */
            if (trimmed.startsWith('template:')) {
              break;
            }

            const match = trimmed.match(
              /^replicas:\s*["']?(\d+)["']?/,
            );

            if (!match) {
              continue;
            }

            const currentReplicas =
              Number(match[1]);

            const nextReplicas =
              currentReplicas + 1;

            lines[index] = line.replace(
              /replicas:\s*["']?\d+["']?/,
              `replicas: ${nextReplicas}`,
            );

            return {
              yaml: lines.join('\n'),
              from: currentReplicas,
              to: nextReplicas,
            };
          }

          return null;
        };

        /*
         * 현재 활성화된 Monaco Editor 우선
         */
        const editors =
          monaco?.editor.getEditors?.()
          ?? [];

        for (const item of editors) {
          const current =
            item.getModel?.()?.getValue()
            ?? item.getValue?.()
            ?? '';

          const result =
            replaceRootSpecReplicas(current);

          if (!result) {
            continue;
          }

          /*
           * 동일 editor에 model + setValue가 모두 있을 수 있으므로
           * model 우선 사용
           */
          const model =
            item.getModel?.();

          if (model) {
            model.setValue(result.yaml);
          } else {
            item.setValue?.(result.yaml);
          }

          return {
            ok: true,
            from: result.from,
            to: result.to,
          };
        }

        /*
         * Editor 객체에서 못 찾은 경우
         * Monaco model 직접 탐색
         */
        const models =
          monaco?.editor.getModels?.()
          ?? [];

        for (const model of models) {
          const current =
            model.getValue();

          const result =
            replaceRootSpecReplicas(current);

          if (!result) {
            continue;
          }

          model.setValue(result.yaml);

          return {
            ok: true,
            from: result.from,
            to: result.to,
          };
        }

        return {
          ok: false,
          from: 0,
          to: 0,
        };
      });

      expect(
        result.ok,
        'YAML spec 아래 replicas 값을 찾지 못했습니다',
      ).toBe(true);

      from = result.from;
      to = result.to;
    }).toPass({
      timeout: 8_000,
    });
  } catch {
    /*
     * Monaco API 접근 실패 시
     * 화면에 렌더링된 replicas 라인을 직접 수정
     */
    const replicaLine = page
      .locator(
        '.monaco-editor .view-lines .view-line',
      )
      .filter({
        hasText: /replicas:\s*\d+/,
      })
      .first();

    await expect(
      replicaLine,
      'YAML spec 아래 replicas 값을 찾지 못했습니다',
    ).toBeVisible({
      timeout: UI_TIMEOUT,
    });

    const text =
      (await replicaLine.textContent())
      ?? '';

    const match =
      text.match(/replicas:\s*(\d+)/);

    if (!match) {
      throw new Error(
        'replicas 현재 값을 확인할 수 없습니다',
      );
    }

    from = Number(match[1]);
    to = from + 1;

    await replicaLine.click();

    /*
     * replicas: 숫자 전체를 직접 선택하기 어려우므로
     * End 이동 후 기존 숫자 길이만큼 삭제
     */
    await page.keyboard.press('End');

    for (
      let index = 0;
      index < String(from).length;
      index++
    ) {
      await page.keyboard.press('Backspace');
    }

    await page.keyboard.type(
      String(to),
    );
  }

  console.log(
    `\nDeployment replicas 변경: ${from} → ${to}`,
  );

  await validate.click();

  await expect(
    page.getByText(
      'The requested YAML can be updated.',
    ),
    'YAML 유효성 검사에 실패했습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const submit = page
    .getByRole('button', {
      name: '수정',
      exact: true,
    })
    .last();

  await expect(
    submit,
  ).toBeEnabled({
    timeout: UI_TIMEOUT,
  });

  await submit.click();

  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: '알림',
    })
    .last();

  await expect(
    confirmDialog,
    '수정 확인 알림이 열리지 않았습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const confirm =
    confirmDialog.getByRole(
      'button',
      {
        name: '확인',
        exact: true,
      },
    );

  await expect(
    confirm,
  ).toBeEnabled({
    timeout: UI_TIMEOUT,
  });

  await confirm.click();

  await expect(
    confirmDialog,
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });

  console.log(
    `Deployment replicas 수정 완료: ${from} → ${to}`,
  );
}

/* 임계치 생성 폼의 .ant-select 순서는 클러스터, 네임스페이스, 초과 여부입니다. */
function criticalPointForm(page: Page) {
  return page
    .locator('.content-body')
    .filter({
      has: page.locator('.ant-segmented'),
    })
    .first();
}

async function chooseFormSelect(
  page: Page,
  index: number,
  label: string,
  value: string,
) {
  const select = criticalPointForm(page)
    .locator('.ant-select')
    .nth(index);

  await expect(
    select,
    `${label} 선택 상자가 보이지 않습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await expect(
    select,
    `${label} 선택 상자가 비활성화 상태입니다`,
  ).not.toHaveClass(/ant-select-disabled/, {
    timeout: UI_TIMEOUT,
  });

  const listId = await select
    .locator('input[role="combobox"]')
    .getAttribute('aria-controls');
  const dropdown = page
    .locator('.ant-select-dropdown')
    .filter({
      has: page.locator(`[id="${listId}"]`),
    });

  await select.locator('.ant-select-selector').click();
  await expect(
    dropdown,
    `${label} 드롭다운이 열리지 않았습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const option = dropdown
    .locator('.ant-select-item-option')
    .filter({
      has: page.locator('.ant-select-item-option-content', {
        hasText: new RegExp(`^${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`),
      }),
    })
    .first();

  await expect(
    option,
    `${label} "${value}" 옵션이 없습니다`,
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await option.click();

  await expect(
    dropdown,
    `${label} 드롭다운이 닫히지 않았습니다`,
  ).toBeHidden({
    timeout: UI_TIMEOUT,
  });
  await expect(
    select.locator('.ant-select-selection-item'),
    `${label}가 "${value}"로 선택되지 않았습니다`,
  ).toHaveText(value, {
    timeout: UI_TIMEOUT,
  });
}

/* 임계치 설정 화면의 생성 폼으로 CPU 2 Core, 50% 초과 규칙을 만듭니다. */
export async function createCriticalPoint(
  page: Page,
  name: string,
) {
  await page
    .getByRole('button', {
      name: /생성/,
    })
    .filter({
      hasText: '생성',
    })
    .first()
    .click();

  await expect(
    page.locator('.ellipsis-text', {
      hasText: /^임계치 생성$/,
    }),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const resource = page
    .locator('.ant-segmented-item')
    .filter({
      has: page.locator('.ant-segmented-item-label', {
        hasText: /^메모리$/,
      }),
    });

  await expect(resource).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await resource.click();
  await expect(resource).toHaveClass(/ant-segmented-item-selected/, {
    timeout: UI_TIMEOUT,
  });

  await chooseFormSelect(page, 0, '클러스터', getClusterName());
  await chooseFormSelect(page, 1, '네임스페이스', getNamespace());

  const nameInput = page.getByPlaceholder('이름을 입력해 주세요.');

  await nameInput.fill(name);
  await page.getByRole('button', {
    name: '중복확인',
    exact: true,
  }).click();
  await expect(
    page.getByText(/사용 가능|사용할 수 있|중복되지/),
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });

  const numberInputs = criticalPointForm(page).locator('.ant-input-number-input');
  const coreInput = numberInputs.nth(0);
  const percentInput = numberInputs.nth(1);

  await expect(
    coreInput,
    'Core 입력 칸이 보이지 않습니다',
  ).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await coreInput.fill('2');
  await expect(coreInput).toHaveValue('2');
  await percentInput.fill('25');
  await expect(percentInput).toHaveValue('25');

  await chooseFormSelect(page, 2, '초과 여부', '초과');

  await page
    .locator('.footer-group')
    .getByRole('button', {
      name: '생성',
      exact: true,
    })
    .click();

  const confirmDialog = page
    .getByRole('dialog')
    .filter({
      hasText: '생성하시겠습니까',
    })
    .last();

  await expect(confirmDialog).toBeVisible({
    timeout: UI_TIMEOUT,
  });
  await confirmDialog.getByRole('button', {
    name: '확인',
    exact: true,
  }).click();
  await expect(confirmDialog).toBeHidden({
    timeout: UI_TIMEOUT,
  });
}