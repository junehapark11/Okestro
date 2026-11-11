import { stdout } from 'node:process';

import { BACK } from '../../utils/menu.mjs';
import { color, line, LINE_WIDTH } from '../../utils/ui.mjs';

import {
  dedupeSelectedRunToLatest,
  filterRunCandidates,
  listContrabassScenarios,
  listScenariosForProducts,
  listViolaScenarios,
  networksMatch,
  partitionRunCandidatesForPick,
  runSelectionDedupeKey,
  scanMergedRunXlsx,
  xlsxPassFailStats,
} from '../integration/run-sources.mjs';
import {
  MAIN_MENU,
  navBackMain,
  opt,
  parseMultiChoice,
  pauseInvalid,
  pauseMessage,
  printCombinedPickScreenHeader,
  readChoice,
  screenOpen,
} from './wizard-cli.mjs';

/** 망 누락 확인에서 [n] 다시 선택 — xlsx 재선택(또는 후보 없으면 상위로) */
const GAP_RESELECT = Symbol('gap-reselect');
import {
  ambiguousGroupsMissingSelection,
  networkPresentCount,
  printAutoPickedRunSummary,
  printAutoPickedRunSummaryForNetwork,
  printMissingRunXlsxCombos,
  printMissingRunXlsxCombosForNetwork,
  printXlsxContextBanner,
  printXlsxContextBannerForScenarioStep,
  printXlsxRow,
  printXlsxTableHeader,
  scenarioLabel,
  sortItemsWithinNetworkGroup,
} from './wizard-pick-xlsx-ui.mjs';
function scenarioRunXlsxCoverage(
  rootDir,
  {
    productMode,
    networks,
    scenarios,
  },
) {
  const allEntries = scanMergedRunXlsx(rootDir);
  const byKey = new Map();

  for (const scen of scenarios) {
    const missingNetworks = networks.filter(net => (
      filterRunCandidates(allEntries, {
        productMode,
        scenarioKeys: [scen.key],
        networks: [net],
      }).length === 0
    ));

    byKey.set(scen.key, {
      missingNetworks,
      hasAll: missingNetworks.length === 0,
    });
  }

  return byKey;
}

function networksWithNoSelectedXlsx(selectedMeta, networks) {
  return networks.filter(
    net => !selectedMeta.some(
      item => networksMatch(item.network, net),
    ),
  );
}

async function confirmSelectedNetworksGap(
  input,
  redraw,
  {
    productTitle,
    selectedMeta,
    networks,
  },
) {
  const missingNets = networksWithNoSelectedXlsx(
    selectedMeta,
    networks,
  );

  if (missingNets.length === 0) {
    return true;
  }

  while (true) {
    redraw?.();
    screenOpen(`${productTitle} — 선택 xlsx 망 확인`);

    stdout.write(
      `\n  ${color.yellow}⚠️ 선택한 xlsx에 다음 망 결과가 없습니다: `
        + `${missingNets.join(', ')}${color.reset}\n`,
    );
    stdout.write(
      `  ${color.dim}계속하면 통합 결과서 해당 망 열이 비어 생성됩니다.${color.reset}\n\n`,
    );

    opt('y', '계속');
    opt('n', '다시 선택');
    navBackMain();
    stdout.write('\n');

    const choice = (await readChoice(input)).trim().toLowerCase();

    if (choice === '0') {
      return MAIN_MENU;
    }

    if (choice === 'b') {
      return BACK;
    }

    if (choice === 'n' || choice === 'no') {
      return GAP_RESELECT;
    }

    if (choice === 'y' || choice === 'yes') {
      return true;
    }

    await pauseInvalid(input);
  }
}
function groupAmbiguousByScenarioKey(items) {
  const byKey = new Map();

  for (const item of items) {
    const key = runSelectionDedupeKey(item);
    const bucket = byKey.get(key);

    if (bucket) {
      bucket.push(item);
    } else {
      byKey.set(key, [item]);
    }
  }

  return [...byKey.values()]
    .map(group => ({
      dedupeKey: runSelectionDedupeKey(group[0]),
      scenarioKey: group[0].scenarioKey,
      label: scenarioLabel(group[0]),
      items: sortItemsWithinNetworkGroup(group),
    }))
    .sort((a, b) => a.label.localeCompare(b.label));
}

function buildAmbiguousPickSteps(networks, pickItems) {
  const steps = [];

  for (const net of networks) {
    const netAmbiguous = pickItems.filter(
      item => networksMatch(item.network, net),
    );

    for (const group of groupAmbiguousByScenarioKey(netAmbiguous)) {
      steps.push({
        net,
        group,
      });
    }
  }

  return steps;
}

function printScenarioPickSectionHeader(
  scenarioTitle,
  count,
  {
    network,
    multiNetwork,
  },
) {
  stdout.write(
    `\n${color.blue}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`,
  );
  stdout.write(
    `  ${color.magenta}▸ ${color.white}${scenarioTitle}${color.reset}`,
  );

  if (multiNetwork) {
    stdout.write(
      `  ${color.dim}｜ ${network}${color.reset}`,
    );
  }

  stdout.write(
    `  ${color.dim}${count}건${color.reset}`
      + `  ${color.cyan}｜ 이 시나리오 run 1개 선택${color.reset}\n`,
  );
}

async function pickAmbiguousItemsByNetwork({
  input,
  redraw,
  productTitle,
  scenarios,
  networks,
  runXlsxCoverage,
  autoPicked,
  pickItems,
  anyNetWithoutXlsx,
  statsCache,
}) {
  const steps = buildAmbiguousPickSteps(networks, pickItems);
  const userPicked = [];
  let stepIndex = 0;
  let lastAutoNet = null;
  const multiNetwork = networks.length > 1;

  while (stepIndex < steps.length) {
    const { net, group } = steps[stepIndex];
    const netAuto = autoPicked.filter(
      item => networksMatch(item.network, net),
    );

    const headerSuffix = multiNetwork
      ? ` · ${net} · ${group.label}`
      : ` · ${group.label}`;
    const stepPos = ` (${stepIndex + 1}/${steps.length})`;
    const omitNetworkColumn = multiNetwork;
    const omitScenarioColumn = true;

    while (true) {
      redraw?.();
      printCombinedPickScreenHeader(
        `${productTitle} — merged xlsx 선택${headerSuffix}${stepPos}`,
        anyNetWithoutXlsx,
      );

      printXlsxContextBannerForScenarioStep({
        productTitle,
        network: net,
        scenarioTitle: group.label,
        pickCount: group.items.length,
        stepIndex,
        stepTotal: steps.length,
        networkOrder: networks,
      });

      if (lastAutoNet !== net && netAuto.length > 0) {
        printAutoPickedRunSummaryForNetwork(net, netAuto);
        lastAutoNet = net;
      }

      printScenarioPickSectionHeader(group.label, group.items.length, {
        network: net,
        multiNetwork,
      });
      stdout.write(
        `${color.dim}${'─'.repeat(LINE_WIDTH)}${color.reset}\n`,
      );
      printXlsxTableHeader({
        omitNetworkColumn,
        omitScenarioColumn,
      });

      const indexed = [];
      let rowNum = 0;

      for (const item of group.items) {
        rowNum += 1;
        indexed.push(item);

        if (!statsCache.has(item.absPath)) {
          statsCache.set(
            item.absPath,
            await xlsxPassFailStats(item.absPath),
          );
        }

        printXlsxRow(
          rowNum,
          item,
          statsCache.get(item.absPath),
          {
            omitNetworkColumn,
            omitScenarioColumn,
          },
        );
      }

      printMissingRunXlsxCombosForNetwork(
        scenarios,
        runXlsxCoverage,
        net,
        group.scenarioKey,
      );

      stdout.write(`\n${line.thin}\n\n`);
      opt(
        'a',
        group.items.length > 1
          ? '최신 run 1건 자동 선택'
          : '이 후보 선택',
      );
      navBackMain();

      const choice = await readChoice(
        input,
        `Select · ${group.label} (1-${indexed.length}) > `,
      );
      const parsed = parseMultiChoice(choice, indexed.length);

      if (parsed.type === 'main') {
        return MAIN_MENU;
      }

      if (parsed.type === 'back') {
        if (stepIndex === 0) {
          return BACK;
        }

        const prev = steps[stepIndex - 1];

        userPicked.splice(
          0,
          userPicked.length,
          ...userPicked.filter(
            item => runSelectionDedupeKey(item) !== prev.group.dedupeKey,
          ),
        );

        lastAutoNet = null;
        stepIndex -= 1;
        break;
      }

      if (parsed.type === 'invalid') {
        await pauseInvalid(input);
        continue;
      }

      const userPickedStep = parsed.indexes.map(n => indexed[n - 1]);

      if (
        ambiguousGroupsMissingSelection(group.items, userPickedStep) > 0
      ) {
        stdout.write(
          `\n  ${color.yellow}이 시나리오에서 run xlsx 번호를 `
            + `하나 이상 골라 주세요.${color.reset}\n`,
        );
        await pauseInvalid(input);
        continue;
      }

      userPicked.push(...userPickedStep);
      stepIndex += 1;
      break;
    }
  }

  const { kept: selected, droppedCount } = dedupeSelectedRunToLatest(
    [...autoPicked, ...userPicked],
  );

  if (droppedCount > 0) {
    stdout.write(
      `\n  ${color.dim}동일 망·시나리오 ${droppedCount}건은 `
        + `최신 수행 시각 run만 사용합니다.${color.reset}\n`,
    );
  }

  return selected;
}

async function combinedProductPickScreen(
  input,
  redraw,
  rootDir,
  {
    productTitle,
    productFilter,
    scenarios,
    networks,
    statsCache,
  },
) {
  if (scenarios.length === 0) {
    return { empty: true };
  }

  const runXlsxCoverage = scenarioRunXlsxCoverage(rootDir, {
    productMode: productFilter,
    networks,
    scenarios,
  });

  const scenarioKeys = scenarios.map(scen => scen.key);
  const allEntries = scanMergedRunXlsx(rootDir);
  const items = filterRunCandidates(allEntries, {
    productMode: productFilter,
    scenarioKeys,
    networks,
  });

  const { autoPicked, ambiguousItems } = partitionRunCandidatesForPick(
    items,
  );
  const pickItems = ambiguousItems;
  const pickCount = pickItems.length;
  const anyNetWithoutXlsx = networks.some(
    net => networkPresentCount(
      scenarios,
      runXlsxCoverage,
      net,
    ) === 0,
  );

  while (true) {
    if (items.length === 0) {
      redraw?.();
      printCombinedPickScreenHeader(
        `${productTitle} — merged xlsx 선택`,
        anyNetWithoutXlsx,
      );
      stdout.write(
        `\n  ${color.yellow}⚠️ 선택 가능한 merged xlsx 가 없습니다.${color.reset}\n`,
      );
      printMissingRunXlsxCombos(
        scenarios,
        runXlsxCoverage,
      );
      navBackMain();
      stdout.write('\n');

      const choice = (await readChoice(input)).trim().toLowerCase();

      if (choice === '0') {
        return MAIN_MENU;
      }

      if (choice === 'b') {
        return BACK;
      }

      await pauseInvalid(input);
      continue;
    }

    if (pickCount === 0) {
      redraw?.();
      printCombinedPickScreenHeader(
        `${productTitle} — merged xlsx 선택`,
        anyNetWithoutXlsx,
      );
      printXlsxContextBanner(
        networks,
        productTitle,
        0,
        autoPicked.length,
      );
      printAutoPickedRunSummary(autoPicked, networks);
      printMissingRunXlsxCombos(
        scenarios,
        runXlsxCoverage,
      );

      const gapOk = await confirmSelectedNetworksGap(
        input,
        redraw,
        {
          productTitle,
          selectedMeta: autoPicked,
          networks,
        },
      );

      if (gapOk === BACK) {
        return BACK;
      }

      if (gapOk === GAP_RESELECT) {
        return BACK;
      }

      if (gapOk === MAIN_MENU) {
        return MAIN_MENU;
      }

      return autoPicked;
    }

    const pickResult = await pickAmbiguousItemsByNetwork({
      input,
      redraw,
      productTitle,
      scenarios,
      networks,
      runXlsxCoverage,
      autoPicked,
      pickItems,
      anyNetWithoutXlsx,
      statsCache,
    });

    if (pickResult === BACK || pickResult === MAIN_MENU) {
      return pickResult;
    }

    const gapOk = await confirmSelectedNetworksGap(
      input,
      redraw,
      {
        productTitle,
        selectedMeta: pickResult,
        networks,
      },
    );

    if (gapOk === BACK) {
      return BACK;
    }

    if (gapOk === GAP_RESELECT) {
      continue;
    }

    if (gapOk === MAIN_MENU) {
      return MAIN_MENU;
    }

    return pickResult;
  }
}

async function screenCombinedProductPick(
  input,
  redraw,
  rootDir,
  productMode,
  networks,
) {
  const statsCache = new Map();
  const pickOpts = {
    networks,
    statsCache,
  };

  if (productMode === 'both') {
    const contrabassScenarios = listContrabassScenarios(rootDir);
    const violaScenarios = listViolaScenarios(rootDir);

    if (contrabassScenarios.length === 0
      && violaScenarios.length === 0) {
      await pauseMessage(
        input,
        '⚠️ report/run 아래 시나리오 폴더가 없습니다.',
      );
      return BACK;
    }

    while (true) {
      const contraPick = await combinedProductPickScreen(
        input,
        redraw,
        rootDir,
        {
          ...pickOpts,
          productTitle: 'CONTRABASS',
          productFilter: 'contrabass',
          scenarios: contrabassScenarios,
        },
      );

      if (contraPick === BACK || contraPick === MAIN_MENU) {
        return contraPick;
      }

      if (contraPick.empty) {
        await pauseMessage(
          input,
          '⚠️ Contrabass 시나리오 폴더가 없습니다.',
        );
        return BACK;
      }

      while (true) {
        const violaPick = await combinedProductPickScreen(
          input,
          redraw,
          rootDir,
          {
            ...pickOpts,
            productTitle: 'VIOLA',
            productFilter: 'viola',
            scenarios: violaScenarios,
          },
        );

        if (violaPick === MAIN_MENU) {
          return MAIN_MENU;
        }

        if (violaPick === BACK) {
          break;
        }

        if (violaPick.empty) {
          await pauseMessage(
            input,
            '⚠️ Viola 시나리오 폴더가 없습니다. Contrabass 선택만 반영합니다.',
          );
          return contraPick;
        }

        return [...contraPick, ...violaPick];
      }
    }
  }

  const scenarios = listScenariosForProducts(
    rootDir,
    productMode,
  );
  const productTitle = productMode === 'viola'
    ? 'VIOLA'
    : 'CONTRABASS';

  const pick = await combinedProductPickScreen(
    input,
    redraw,
    rootDir,
    {
      ...pickOpts,
      productTitle,
      productFilter: productMode,
      scenarios,
    },
  );

  if (pick === BACK || pick === MAIN_MENU) {
    return pick;
  }

  if (pick.empty) {
    await pauseMessage(
      input,
      '⚠️ report/run 아래 시나리오 폴더가 없습니다.',
    );
    return BACK;
  }

  return pick;
}
export {
  screenCombinedProductPick,
};
