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
  contrabassLauncher,
} from './product/contrabass/launcher/index.mjs';

const rootDir = process.cwd();
const productDir = resolve(rootDir, 'product');

const productOrder = [
  'contrabass',
  'viola',
];
const hiddenProducts = new Set([
  'bootfactory',
]);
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

      return statSync(path).isDirectory()
        && !hiddenProducts.has(name);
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

      return statSync(path).isDirectory()
        && containsSpec(path);
    })
    .sort();
}

function createInput() {
  return createInterface({
    input: stdin,
    output: stdout,
  });
}

function waitForEnter() {
  const wait = createInput();

  return wait.question('계속하려면 Enter를 누르세요...').then(() => {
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
      {},
      showTitle,
    );

    if (commonEnv === QUIT) {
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
          productLauncher?.configureEnvironment,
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
              stdout.write(`\n${line.double}\n`);
              stdout.write(
                `▶ 실행: ${color.cyan}${item.target}${color.reset}\n\n`,
              );
              const exitCode = await runTests(
                item.target,
                request.values,
                item.runnerOptions,
              );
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
            stdout.write('\n');
            stdout.write(
              passed
                ? `${color.green}${request.successMessage}${color.reset}\n`
                : `${color.red}${request.failureMessage}${color.reset}\n`,
            );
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
              letterChoices: [
                {
                  key: 'a',
                  label: '전체 시나리오 실행',
                  value: '전체',
                },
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
            && !containsSpec(resolve(productPath, scenario))
          ) {
            stdout.write(
              `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
            );
            await input.question('계속하려면 Enter를 누르세요...');
            continue;
          }

          const target = scenario === '전체'
            ? `product/${product}`
            : `product/${product}/${scenario}`;

          input.close();
          stdout.write(`\n${line.double}\n`);
          stdout.write(
            `▶ 실행: ${color.cyan}${target}${color.reset}\n\n`,
          );
          const exitCode = await runTests(
            target,
            env.values,
          );

          stdout.write('\n');
          stdout.write(
            exitCode === 0
              ? `${color.green}시나리오 수행 성공${color.reset}\n`
              : `${color.red}시나리오 수행 실패${color.reset}\n`,
          );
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
