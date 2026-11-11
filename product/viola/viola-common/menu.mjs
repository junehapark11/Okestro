import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  createInterface,
} from 'node:readline/promises';
import {
  resolve,
} from 'node:path';
import {
  stdin,
  stdout,
} from 'node:process';

import {
  formatTestExecutionDisplay,
  resolveTestExecution,
  TEST_EXECUTION_ENV,
  TEST_EXECUTION_LABEL,
  warnMissingTestExecution,
} from '../../../common/env/execution-network.mjs';
import {
  end_log,
  init_log,
  writeRunPreamble,
} from '../../../common/logging/scenario-log.mjs';
import {
  finalizeViolaScenarioReport,
} from '../../../common/reporting/product-report/finalize-viola-report.mjs';
import {
  runStampFromMs,
} from '../../../common/reporting/run-stamp.mjs';
import {
  BACK,
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  runViolaBatch,
  selectViolaBatch,
} from '../all/batch.mjs';
import {
  runImagePush,
} from './ssh/image-push.mjs';
import {
  listViolaScenarioMenuFolders,
  listViolaScenarioSpecTargets,
  resolveViolaLogContext,
  violaMenuLabel,
} from './scenarios.mjs';

export {
  configureViolaFromApi as configureViolaEnvironment,
} from './api/api-config.mjs';

function containsSpec(directory) {
  return readdirSync(directory).some(entry => {
    const path = resolve(directory, entry);

    if (statSync(path).isDirectory()) {
      return containsSpec(path);
    }

    return entry.endsWith('.spec.ts');
  });
}

function createInput() {
  return createInterface({
    input: stdin,
    output: stdout,
  });
}

function waitForEnter() {
  const wait = createInput();

  return wait.question('[Enter] 계속 진행').then(() => {
    wait.close();
  });
}

function printViolaScenarioMenuHeader(values) {
  stdout.write(
    `  ${color.dim}${TEST_EXECUTION_LABEL}:${color.reset} `
    + `${formatTestExecutionDisplay(values)}\n`,
  );
}

/*
 * Viola 시나리오 메뉴와 실행입니다.
 * 이미지 Push, 전체 실행, 리소스 삭제, 개별 시나리오를 여기서 고르고 실행합니다.
 * 이전 메뉴를 고르면 환경 설정으로 돌아갑니다.
 */
export async function runViolaMenu({
  input,
  env,
  rootDir,
  productPath,
  showTitle,
  runTests,
  environment,
}) {
  let currentInput = input;
  const scenarios = listViolaScenarioMenuFolders(productPath);

  while (true) {
    env = environment.loadEnv();

    const scenario = await select(
      currentInput,
      scenarios,
      {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        formatChoice: choice => {
          const label = violaMenuLabel(choice);

          return String(label).includes('지원 예정')
            ? `${color.dim}${color.yellow}${label}${color.reset}`
            : label;
        },
        letterChoices: [
          {
            key: 'i',
            label: 'Docker/Helm 이미지 Push - 시나리오 수행 전 실행',
            value: '이미지푸시',
            position: 'top',
          },
          {
            key: 'a',
            label: '전체 시나리오 실행',
            value: '전체',
          },
          {
            key: 'd',
            label: '리소스 삭제',
            value: '삭제',
            spacerBefore: true,
          },
        ],
        redraw: () => {
          showTitle();
          stdout.write('\n▶ 시나리오 선택\n\n');
          printViolaScenarioMenuHeader(env.values);
        },
      },
    );

    if (scenario === BACK) {
      return {
        input: currentInput,
      };
    }

    if (scenario === '이미지푸시') {
      await runImagePush(currentInput, showTitle, environment);
      continue;
    }

    if (
      scenario !== '전체'
      && scenario !== '삭제'
      && !containsSpec(resolve(productPath, scenario))
    ) {
      const label = violaMenuLabel(scenario);
      const planned = String(label).includes('지원 예정');
      stdout.write(
        planned
          ? `\n${color.yellow}ℹ️ ${label}은(는) 아직 지원 예정입니다.${color.reset}\n\n`
          : `\n${color.yellow}ℹ️ ${label}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await currentInput.question('[Enter] 계속 진행');
      continue;
    }

    if (scenario === '전체') {
      const batch = await selectViolaBatch(currentInput, {
        productPath,
        showTitle,
        values: env.values,
      });

      if (batch.kind !== 'run') {
        continue;
      }

      const batchExecutionNetwork = resolveTestExecution(env.values);

      if (!batchExecutionNetwork) {
        warnMissingTestExecution();
        await currentInput.question('[Enter] 계속 진행');
        continue;
      }

      currentInput.close();
      await runViolaBatch({
        rootDir,
        values: {
          ...env.values,
          [TEST_EXECUTION_ENV]: batchExecutionNetwork,
        },
        runTests,
        scenarios: batch.scenarios,
        requirementLabel: batch.requirementLabel,
        precheckPassed: batch.precheckPassed,
        precheckByNumber: batch.precheckByNumber,
        storageClassByKey: batch.storageClassByKey,
        executionNetwork: batchExecutionNetwork,
      });
      await waitForEnter();
      currentInput = createInput();
      continue;
    }

    const isDelete = scenario === '삭제';
    const specTargets = isDelete
      ? ['product/viola/viola-common/delete/delete.spec.ts']
      : listViolaScenarioSpecTargets(productPath, scenario);

    if (!isDelete && specTargets.length === 0) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${violaMenuLabel(scenario)}에 실행할 spec.ts가 없습니다.${color.reset}\n\n`,
      );
      await currentInput.question('[Enter] 계속 진행');
      continue;
    }

    let executionNetwork;
    let runValues = {
      ...env.values,
    };

    if (isDelete) {
      delete runValues[TEST_EXECUTION_ENV];
    } else {
      executionNetwork = resolveTestExecution(env.values);

      if (!executionNetwork) {
        warnMissingTestExecution();
        await currentInput.question('[Enter] 계속 진행');
        continue;
      }

      runValues = {
        ...env.values,
        [TEST_EXECUTION_ENV]: executionNetwork,
      };
    }

    const runStartedAt = Date.now();
    const runStamp = runStampFromMs(runStartedAt);
    const logScenario = isDelete ? '리소스 삭제' : scenario;

    currentInput.close();

    const logSession = await init_log({
      rootDir,
      ...resolveViolaLogContext(logScenario),
      target: specTargets[0],
      ...(executionNetwork
        ? { executionNetwork }
        : {}),
    });

    let scenarioFailed = false;

    for (const target of specTargets) {
      writeRunPreamble(
        logSession,
        target,
      );

      const exitCode = await runTests(
        target,
        runValues,
        {
          logSession,
          runStartedAt,
          runStamp,
          args: [
            '--workers=1',
            '--project=chromium',
          ],
        },
      );

      if (exitCode !== 0) {
        scenarioFailed = true;
      }
    }

    if (!isDelete) {
      await finalizeViolaScenarioReport({
        rootDir,
        scenarioName: logScenario,
        runStamp,
        runStartedAt,
        executionNetwork,
      });
    }

    if (scenarioFailed) {
      logSession.writeLine('❌ 시나리오 실행이 실패했습니다.');
    }

    await end_log(logSession);
    await waitForEnter();
    currentInput = createInput();
  }
}
