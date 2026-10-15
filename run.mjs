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
} from './common/env-config.mjs';
import {
  createRunner,
} from './common/runner.mjs';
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
  end_log,
  init_log,
  resolveContrabassLogContext,
  resolveViolaLogContext,
  writeRunPreamble,
} from './common/log/scenario-log.mjs';
import {
  contrabassSpecLabel,
} from './product/contrabass/launcher/config.mjs';
import {
  contrabassLauncher,
} from './product/contrabass/launcher/index.mjs';
import {
  configureViolaFromApi,
} from './product/viola/viola-common/api-config.mjs';

const rootDir = process.cwd();
const productDir = resolve(rootDir, 'product');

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

function listProducts(directory) {
  return readdirSync(directory)
    .filter(name => {
      const path = resolve(directory, name);

      return statSync(path).isDirectory();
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

function directoriesWithSpecs(directory) {
  return readdirSync(directory)
    .filter(name => {
      const path = resolve(directory, name);

      if (!statSync(path).isDirectory() || name === 'viola-common') {
        return false;
      }

      // S10처럼 지원 예정 폴더는 spec이 없어도 메뉴에 노출합니다.
      return containsSpec(path) || /^S\d+/.test(name);
    })
    .sort((a, b) => {
      const numA = Number(a.match(/^S(\d+)/)?.[1] ?? NaN);
      const numB = Number(b.match(/^S(\d+)/)?.[1] ?? NaN);

      if (!Number.isNaN(numA) && !Number.isNaN(numB) && numA !== numB) {
        return numA - numB;
      }

      return a.localeCompare(b);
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
        products,
        {
          showDivider: false,
          backLabel: '이전 메뉴로 돌아가기',
          formatChoice: name => name.toUpperCase(),
          redraw: () => {
            showTitle();
            stdout.write(`\n▶ 제품 선택\n`);
          },
        },
      );

      if (product === BACK) {
        break;
      }

      const productLauncher = product === 'contrabass'
        ? contrabassLauncher
        : undefined;
      const configureEnvironment = product === 'contrabass'
        ? contrabassLauncher.configureEnvironment
        : product === 'viola'
          ? configureViolaFromApi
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

            input.close();
            let passed = true;

            for (const item of request.targets) {
              const scenarioLabel = request.logScenario
                ?? (
                  item.target.endsWith('.spec.ts')
                    ? contrabassSpecLabel(
                      resolve(rootDir, item.target),
                    )
                    : undefined
                );
              const logContext = resolveContrabassLogContext(
                rootDir,
                item.target,
                scenarioLabel,
              );
              const logSession = await init_log({
                rootDir,
                ...logContext,
                target: item.target,
              });

              writeRunPreamble(
                logSession,
                item.target,
              );

              const runStartedAt = Date.now();
              const exitCode = await runTests(
                item.target,
                request.values,
                {
                  ...item.runnerOptions,
                  logSession,
                  runStartedAt,
                  mergeTarget: item.target.includes(
                    'product/contrabass/create',
                  )
                    ? item.target
                    : '',
                },
              );

              await end_log(logSession);

              if (exitCode !== 0) passed = false;
            }

            input = createInput();
            await productLauncher.completeRequest({
              request,
              passed,
              input,
              showTitle,
              rootDir,
            });
            input.close();
            await waitForEnter();
            input = createInput();
          }
          continue;
        }

        const scenarios = directoriesWithSpecs(productPath);

        while (true) {
          const scenario = await select(
            input,
            scenarios,
            {
              showDivider: false,
              backLabel: '이전 메뉴로 돌아가기',
              backPosition: 'top',
              formatChoice: choice => (
                String(choice).includes('지원 예정')
                  ? `${color.dim}${color.yellow}${choice}${color.reset}`
                  : choice
              ),
              letterChoices: [
                {
                  key: 'a',
                  label: '전체 시나리오 실행',
                  value: '전체',
                },
                ...(product === 'viola'
                  ? [{
                    key: 'd',
                    label: '리소스 삭제',
                    value: '삭제',
                    spacerBefore: true,
                  }]
                  : []),
              ],
              redraw: () => {
                showTitle();
                stdout.write('\n▶ 시나리오 선택\n');
              },
            },
          );

          if (scenario === BACK) break;

          if (
            scenario !== '전체'
            && scenario !== '삭제'
            && !containsSpec(resolve(productPath, scenario))
          ) {
            const planned = String(scenario).includes('지원 예정');
            stdout.write(
              planned
                ? `\n${color.yellow}ℹ️ ${scenario}은(는) 아직 지원 예정입니다.${color.reset}\n\n`
                : `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
            );
            await input.question('[Enter] 계속 진행');
            continue;
          }

          const isDelete = scenario === '삭제';
          const target = isDelete
            ? 'product/viola/viola-common/delete/delete.spec.ts'
            : scenario === '전체'
              ? `product/${product}`
              : `product/${product}/${scenario}`;

          input.close();

          const logSession = await init_log({
            rootDir,
            ...resolveViolaLogContext(
              isDelete ? '리소스 삭제' : scenario,
            ),
            target,
          });

          writeRunPreamble(
            logSession,
            target,
          );

          const exitCode = await runTests(
            target,
            env.values,
            {
              logSession,
              args: scenario === '전체' && product === 'viola'
                ? ['--grep-invert', '리소스 삭제']
                : [],
            },
          );

          await end_log(logSession);
          await waitForEnter();
          input = createInput();
        }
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
