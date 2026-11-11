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
  createEnvironmentManager,
} from './common/env/env-config.mjs';
import {
  createRunner,
} from './common/runner.mjs';
import { runAttachEvidenceWizard } from './common/reporting/wizard/wizard-attach.mjs';
import { MAIN_MENU as REPORT_MAIN_MENU } from './common/reporting/wizard/wizard-cli.mjs';
import { runIntegrationReportWizard } from './common/reporting/wizard/wizard-integration.mjs';
import {
  BACK,
  QUIT,
  select,
} from './common/utils/menu.mjs';
import {
  color,
  line,
  printHeader,
} from './common/utils/ui.mjs';
import {
  CHANGE_TEST_EXECUTION_ACTION_LABEL,
  CHANGE_TEST_EXECUTION_MENU,
  changeTestExecution,
  formatTestExecutionDisplay,
  resolveTestExecution,
  TEST_EXECUTION_ENV,
  TEST_EXECUTION_LABEL,
  warnMissingTestExecution,
} from './common/env/execution-network.mjs';
import {
  end_log,
  init_log,
  resolveContrabassLogContext,
  writeRunPreamble,
} from './common/logging/scenario-log.mjs';
import {
  runStampFromMs,
} from './common/reporting/run-stamp.mjs';
import {
  contrabassRunnerOptions,
  contrabassSpecLabel,
  expandContrabassRunTargets,
} from './product/contrabass/launcher/config.mjs';
import {
  contrabassLauncher,
} from './product/contrabass/launcher/index.mjs';
import {
  configureViolaEnvironment,
  runViolaMenu,
} from './product/viola/viola-common/menu.mjs';

const rootDir = process.cwd();
const productDir = resolve(rootDir, 'product');

const reportMenus = [
  '통합 결과서 생성',
  '최종 결과서에 이미지 첨부',
];

const productOrder = [
  'contrabass',
  'viola',
];
const environment = createEnvironmentManager(rootDir);
const runTests = createRunner({
  rootDir,
  envPath: environment.envPath,
});

function containsSpec(directory) {
  return readdirSync(directory).some(entry => {
    const path = resolve(directory, entry);

    if (statSync(path).isDirectory()) {
      return containsSpec(path);
    }

    return entry.endsWith('.spec.ts');
  });
}

const hiddenProducts = new Set([
  'tc_template',
]);

function listProducts(directory) {
  return readdirSync(directory)
    .filter(name => {
      const path = resolve(directory, name);

      return statSync(path).isDirectory()
        && !hiddenProducts.has(name.toLowerCase());
    })
    .sort((a, b) => {
      const orderA = productOrder.indexOf(a);
      const orderB = productOrder.indexOf(b);

      if (orderA === -1 && orderB === -1) {
        return a.localeCompare(b);
      }

      if (orderA === -1) {
        return 1;
      }

      if (orderB === -1) {
        return -1;
      }

      return orderA - orderB;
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

function quit(input) {
  stdout.write(
    `\n${color.dim}스크립트를 종료합니다.${color.reset}\n`,
  );
  input.close();
  process.exit(0);
}

let input = createInput();

try {
  await environment.ensureEnvFile();

  const products = listProducts(productDir);

  let env = environment.loadEnv();
  const scriptVersion = env.values.SCRIPT_VERSION;

  if (!scriptVersion) {
    throw new Error(
      '❌ .env 파일에 SCRIPT_VERSION 값을 설정해주세요',
    );
  }

  let product;

  const showTitle = () => {
    console.clear();
    printHeader(products, scriptVersion);
  };

  while (true) {
    const commonEnv = await environment.confirmEnvSection(
      input,
      '환경 설정\n',
      [
        'root',
        'bootfactory',
      ],
      '공통',
      {
        backLabel: '종료하기',
      },
      showTitle,
    );

    if (commonEnv === QUIT || commonEnv === BACK) {
      quit(input);
    }

    env = commonEnv;

    while (true) {
      product = await select(
        input,
        [
          ...products,
          ...reportMenus,
        ],
        {
          backLabel: '종료하기',
          prompt: 'Select > ',
          heading: '▸ 메인 메뉴 ｜ 실행 항목 선택',
          sections: {
            0: '테스트 실행',
            [products.length]: '테스트 결과',
          },
          formatChoice: choice => (
            reportMenus.includes(choice)
              ? choice
              : choice.toUpperCase()
          ),
          letterChoices: [
            {
              key: 'm',
              label: CHANGE_TEST_EXECUTION_ACTION_LABEL,
              value: CHANGE_TEST_EXECUTION_MENU,
              position: 'top',
            },
          ],
          subheading: () => {
            stdout.write(
              `  ${color.dim}${TEST_EXECUTION_LABEL}:${color.reset} `
              + `${formatTestExecutionDisplay(env.values)}`,
            );
          },
          redraw: showTitle,
        },
      );

      if (product === BACK) {
        quit(input);
      }

      if (product === CHANGE_TEST_EXECUTION_MENU) {
        const changeResult = await changeTestExecution(
          input,
          environment,
          {
            currentValue: resolveTestExecution(env.values),
          },
        );

        if (changeResult === QUIT) {
          quit(input);
        }

        env = environment.loadEnv();
        continue;
      }

      if (product === '통합 결과서 생성') {
        const reportRc = await runIntegrationReportWizard({
          input,
          rootDir,
          redraw: showTitle,
        });

        if (reportRc === BACK || reportRc === REPORT_MAIN_MENU) {
          continue;
        }

        continue;
      }

      if (product === '최종 결과서에 이미지 첨부') {
        await runAttachEvidenceWizard({
          input,
          rootDir,
          redraw: showTitle,
        });
        continue;
      }

      if (reportMenus.includes(product)) {
        stdout.write(
          `\n${color.yellow}ℹ️ ${product}은(는) 아직 지원 예정입니다.${color.reset}\n\n`,
        );
        await input.question('[Enter] 계속 진행');
        continue;
      }

      const productLauncher = product === 'contrabass'
        ? contrabassLauncher
        : undefined;
      const configureEnvironment = product === 'contrabass'
        ? contrabassLauncher.configureEnvironment
        : product === 'viola'
          ? configureViolaEnvironment
          : undefined;

      while (true) {
        const productEnv = await environment.confirmEnvSection(
          input,
          `${product.toUpperCase()} 환경 설정\n`,
          [product],
          product.toUpperCase(),
          {
            backLabel: productLauncher?.environmentBackLabel
              ?? '이전 단계로 돌아가기',
          },
          showTitle,
          configureEnvironment,
        );

        if (productEnv === QUIT) {
          quit(input);
        }

        if (productEnv === BACK) {
          break;
        }

        env = productEnv;

        const productPath = resolve(productDir, product);

        if (!containsSpec(productPath)) {
          throw new Error(
            `❌ product/${product}에 실행할 .spec.ts 파일이 없습니다`,
          );
        }

        if (productLauncher) {
          while (true) {
            const request = await productLauncher.selectRequest({
              input,
              env,
              rootDir,
              showTitle,
            });

            if (request.kind === 'quit') {
              quit(input);
            }
            if (request.kind === 'back') {
              break;
            }
            if (request.kind === 'continue') {
              continue;
            }

            if (request.notice) {
              stdout.write(`\n${request.notice}\n`);
            }

            const executionNetwork = request.skipExecutionNetworkPrompt
              ? ''
              : resolveTestExecution({
                ...env.values,
                ...request.values,
              });

            if (
              !request.skipExecutionNetworkPrompt
              && !executionNetwork
            ) {
              warnMissingTestExecution();
              await input.question('[Enter] 계속 진행');
              continue;
            }

            const runBatchStartedAt = Date.now();
            const runBatchStamp = runStampFromMs(runBatchStartedAt);
            const runValues = {
              ...request.values,
              // 이미지 업로드 등 수행망 없는 실행은 빈 값으로 덮어써야
              // process.env.TEST_EXECUTION이 캡처 폴더명에 붙지 않는다.
              [TEST_EXECUTION_ENV]: executionNetwork,
            };

            input.close();
            let passed = true;

            for (const item of request.targets) {
              const expandedTargets = expandContrabassRunTargets(
                rootDir,
                item.target,
              );

              for (const target of expandedTargets) {
                const runnerOptions = {
                  ...(item.runnerOptions ?? {}),
                  ...contrabassRunnerOptions(target),
                };
                const scenarioLabel = request.logScenario
                  ?? (
                    target.endsWith('.spec.ts')
                      ? contrabassSpecLabel(
                        resolve(rootDir, target),
                      )
                      : undefined
                  );
                const logContext = resolveContrabassLogContext(
                  rootDir,
                  target,
                  scenarioLabel,
                );
                const logSession = await init_log({
                  rootDir,
                  ...logContext,
                  target,
                  executionNetwork,
                });

                writeRunPreamble(
                  logSession,
                  target,
                );

                const exitCode = await runTests(
                  target,
                  runValues,
                  {
                    ...runnerOptions,
                    logSession,
                    runStartedAt: runBatchStartedAt,
                    runStamp: runBatchStamp,
                    mergeTarget: (
                      target.includes('product/contrabass/create')
                      || target.includes('product/contrabass/delete')
                    )
                      ? target
                      : '',
                  },
                );

                await end_log(logSession);

                if (exitCode !== 0) passed = false;
              }
            }

            input = createInput();
            const completion = await productLauncher.completeRequest({
              request,
              passed,
              input,
              showTitle,
              rootDir,
              env,
            });
            input.close();
            if (!completion?.skipWaitForEnter) {
              await waitForEnter();
            }
            input = createInput();
          }
          continue;
        }

        if (product === 'viola') {
          const menu = await runViolaMenu({
            input,
            env,
            rootDir,
            productPath,
            showTitle,
            runTests,
            environment,
          });

          input = menu.input;
          env = environment.loadEnv();
          continue;
        }

        stdout.write(
          `\n${color.yellow}ℹ️ ${product.toUpperCase()} 실행 메뉴가 없습니다.${color.reset}\n\n`,
        );
        await input.question('[Enter] 계속 진행');
      }
    }
  }
} catch (error) {
  input.close();
  console.error(
    error instanceof Error
      ? error.message
      : error,
  );
  process.exitCode = 1;
}
