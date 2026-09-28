import {
  relative,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  BACK,
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  CONTRABASS_FLOWS,
  CONTRABASS_IMAGE_UPLOAD_LABEL,
  CONTRABASS_INDIVIDUAL_SCENARIO_LABEL,
  CONTRABASS_RESOURCE_INFO_LABEL,
  containsContrabassSpec,
  contrabassRunnerOptions,
  contrabassScenarioDirectories,
  contrabassSpecFiles,
  contrabassSpecLabel,
} from './config.mjs';
import {
  promptContrabassImageUpload,
} from './image-upload.mjs';
import {
  chooseContrabassUploadedImage,
  showContrabassResourceInfo,
} from './resource-info.mjs';

async function selectAction(input) {
  stdout.write('\n▶ CONTRABASS 메뉴\n\n');
  stdout.write('테스트 실행\n');
  stdout.write('[1] 생성\n');
  stdout.write('[2] 삭제\n\n');
  stdout.write('관리 메뉴\n');
  stdout.write(`[3] ${CONTRABASS_RESOURCE_INFO_LABEL}\n`);
  stdout.write(`[4] ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n\n`);
  stdout.write('[0] 이전 메뉴로 돌아가기\n\n');

  const answer = (await input.question('Select> ')).trim();
  if (answer === '0') return BACK;
  if (answer === '1') return CONTRABASS_FLOWS[0];
  if (answer === '2') return CONTRABASS_FLOWS[1];
  if (answer === '3') return CONTRABASS_RESOURCE_INFO_LABEL;
  if (answer === '4') return CONTRABASS_IMAGE_UPLOAD_LABEL;
  throw new Error(`❌ 잘못된 선택입니다: ${answer}`);
}

async function selectIndividualScenario(
  input,
  scenarios,
  scenarioPath,
  flow,
  showTitle,
  rootDir,
) {
  while (true) {
    const scenario = await select(
      input,
      scenarios.filter(name => (
        containsContrabassSpec(resolve(scenarioPath, name))
      )),
      {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        redraw: () => {
          showTitle();
          stdout.write(`\n▶ ${flow.label} 개별 실행 모듈 선택\n`);
        },
      },
    );

    if (scenario === BACK) return BACK;

    const specs = contrabassSpecFiles(resolve(scenarioPath, scenario));
    if (specs.length === 0) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 개별 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('계속하려면 Enter를 누르세요...');
      continue;
    }

    const labels = specs.map(contrabassSpecLabel);
    const selected = await select(input, labels, {
      showDivider: false,
      backLabel: '모듈 선택으로 돌아가기',
      backPosition: 'top',
      redraw: () => {
        showTitle();
        stdout.write(`\n▶ ${scenario} 개별 시나리오 선택\n`);
        if (scenario === '02_nova') {
          stdout.write(
            `${color.yellow}※ 일부 시나리오는 앞선 시나리오에서 생성한 자원이 필요합니다.${color.reset}\n`,
          );
        }
      },
    });

    if (selected === BACK) continue;

    const selectedIndex = labels.indexOf(selected);
    return relative(rootDir, specs[selectedIndex]).replaceAll('\\', '/');
  }
}

function runTargets(targets) {
  return targets.map(target => ({
    target,
    runnerOptions: contrabassRunnerOptions(target),
  }));
}

export async function selectContrabassRequest({
  input,
  env,
  rootDir,
  showTitle,
}) {
  const productPath = resolve(rootDir, 'product', 'contrabass');
  showTitle();
  const action = await selectAction(input);

  if (action === BACK) return { kind: 'back' };
  if (action === CONTRABASS_RESOURCE_INFO_LABEL) {
    await showContrabassResourceInfo(input, showTitle, rootDir);
    return { kind: 'continue' };
  }
  if (action === CONTRABASS_IMAGE_UPLOAD_LABEL) {
    const uploadValues = await promptContrabassImageUpload(
      input,
      showTitle,
      {
        rootDir,
        projectName: env.values.TEST_PROJECT_NAME,
      },
    );
    if (uploadValues === BACK) return { kind: 'continue' };
    if (uploadValues === QUIT) return { kind: 'quit' };

    const target = 'product/contrabass/create/01_preconditions/10_INT_CON_004.spec.ts';
    return {
      kind: 'run',
      targets: runTargets([target]),
      values: {
        ...env.values,
        ...uploadValues,
      },
      logScenario: '이미지 업로드',
      notice: '이미지 업로드가 ACTIVE가 될 때까지 브라우저 페이지를 조작하지 마세요.',
      successMessage: '이미지 업로드 성공',
      failureMessage: '이미지 업로드 실패',
      afterSuccess: 'chooseUploadedImage',
    };
  }

  const flow = action;
  const scenarioPath = resolve(productPath, flow.directory);
  const targetRoot = `product/contrabass/${flow.directory}`;
  const scenarios = contrabassScenarioDirectories(scenarioPath);

  while (true) {
    const scenario = await select(input, scenarios, {
      showDivider: false,
      backLabel: '이전 메뉴로 돌아가기',
      backPosition: 'top',
      letterChoices: [
        {
          key: 'a',
          label: '전체 시나리오 실행',
          value: '전체',
        },
        {
          key: 's',
          label: CONTRABASS_INDIVIDUAL_SCENARIO_LABEL,
        },
      ],
      redraw: () => {
        showTitle();
        stdout.write(`\n▶ ${flow.label} 시나리오 선택\n`);
      },
    });

    if (scenario === BACK) return { kind: 'continue' };

    let individualTarget;
    if (scenario === CONTRABASS_INDIVIDUAL_SCENARIO_LABEL) {
      individualTarget = await selectIndividualScenario(
        input,
        scenarios,
        scenarioPath,
        flow,
        showTitle,
        rootDir,
      );
      if (individualTarget === BACK) continue;
    }

    if (
      !individualTarget
      && scenario !== '전체'
      && !containsContrabassSpec(resolve(scenarioPath, scenario))
    ) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('계속하려면 Enter를 누르세요...');
      continue;
    }

    const targets = individualTarget
      ? [individualTarget]
      : scenario === '전체' && flow.directory === 'delete'
        ? [...scenarios]
          .filter(name => containsContrabassSpec(resolve(scenarioPath, name)))
          .reverse()
          .map(name => `${targetRoot}/${name}`)
        : [scenario === '전체' ? targetRoot : `${targetRoot}/${scenario}`];

    return {
      kind: 'run',
      targets: runTargets(targets),
      values: {
        ...env.values,
        ...(individualTarget ? { PW_INDIVIDUAL_SCENARIO: '1' } : {}),
      },
      successMessage: '시나리오 수행 성공',
      failureMessage: '시나리오 수행 실패',
    };
  }
}

export async function completeContrabassRequest({
  request,
  passed,
  input,
  showTitle,
  rootDir,
}) {
  if (passed && request.afterSuccess === 'chooseUploadedImage') {
    await chooseContrabassUploadedImage(input, showTitle, rootDir);
  }
}

async function configureEnvironment(...args) {
  const { configureContrabassFromApi } = await import('./api-config.mjs');
  return configureContrabassFromApi(...args);
}

export const contrabassLauncher = {
  environmentBackLabel: '이전 메뉴로 돌아가기',
  configureEnvironment,
  selectRequest: selectContrabassRequest,
  completeRequest: completeContrabassRequest,
};
