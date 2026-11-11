import {
  stdout,
} from 'node:process';

import {
  BACK,
} from '../../utils/menu.mjs';
import {
  color,
} from '../../utils/ui.mjs';
import {
  readdirSync,
  readFileSync,
  existsSync,
  statSync,
} from 'node:fs';
import {
  basename,
  dirname,
  join,
  resolve,
} from 'node:path';

import {
  attachEvidenceToReport,
} from '../integration/image_xlsx/index.mjs';
import {
  OUTPUT_BASENAME,
  RESULT_DIR_REL,
  STAGING_DIR_REL,
} from '../integration/constants.mjs';
import {
  parseMergedRunXlsx,
} from '../integration/run-sources.mjs';
import {
  MAIN_MENU,
  evidenceProgressPrinter,
  formatMB,
  navBackMain,
  opt,
  printEvidenceSummary,
  readChoice,
  screenOpen,
} from './wizard-cli.mjs';
import {
  formatPerformStamp,
  screenCombinedProductPick,
  screenNetworks,
  screenProduct,
} from './wizard-pick.mjs';
function isEvidenceAttachmentOutput(fileName) {
  return /_증적(-\d+)?\.xlsx$/i.test(fileName);
}

function productModeFromReportPath(reportPath) {
  const base = basename(reportPath, '.xlsx');

  if (base.startsWith(OUTPUT_BASENAME.both)) {
    return 'both';
  }

  if (base.startsWith(OUTPUT_BASENAME.contrabass)) {
    return 'contrabass';
  }

  if (base.startsWith(OUTPUT_BASENAME.viola)) {
    return 'viola';
  }

  return null;
}

/** 통합 결과서 생성 시 남긴 .staging 메타 (있으면 run xlsx 재선택 생략) */
function buildStagingMetaIndex(rootDir) {
  const stagingRoot = join(rootDir, STAGING_DIR_REL);
  let sessions = [];

  try {
    sessions = readdirSync(stagingRoot);
  } catch {
    return new Map();
  }

  const byOutput = new Map();

  for (const session of sessions.sort()) {
    try {
      const selection = JSON.parse(readFileSync(
        join(stagingRoot, session, 'selection.json'),
        'utf8',
      ));

      if (!selection.outputPath || !existsSync(selection.outputPath)) {
        continue;
      }

      const selectedMeta = (selection.files ?? [])
        .filter(path => existsSync(path))
        .map(path => parseMergedRunXlsx(path))
        .filter(Boolean);

      const outputKey = resolve(selection.outputPath);

      // 같은 파일을 다시 만든 경우 최신 세션 기준
      byOutput.set(outputKey, {
        session,
        outputPath: selection.outputPath,
        productMode: selection.productMode,
        networkOrder: selection.networkOrder ?? [],
        selectedMeta,
      });
    } catch {
      // 손상된 selection.json 은 건너뜀
    }
  }

  return byOutput;
}

function listResultReportFiles(rootDir) {
  const dir = join(rootDir, RESULT_DIR_REL);
  let names = [];

  try {
    names = readdirSync(dir);
  } catch {
    return [];
  }

  return names
    .filter(name => (
      name.endsWith('.xlsx')
      && !isEvidenceAttachmentOutput(name)
    ))
    .map(name => join(dir, name))
    .filter(path => existsSync(path))
    .sort((a, b) => {
      try {
        return statSync(b).mtimeMs - statSync(a).mtimeMs;
      } catch {
        return 0;
      }
    });
}

function formatReportListHint(reportPath, staging) {
  if (staging?.selectedMeta?.length) {
    return `${staging.networkOrder.join(', ')} · run xlsx ${staging.selectedMeta.length}개 · ${formatPerformStamp(staging.session)}`;
  }

  const inferred = productModeFromReportPath(reportPath);

  if (inferred) {
    return `${inferred} · run xlsx는 다음 단계에서 선택`;
  }

  return 'run xlsx는 다음 단계에서 선택';
}

async function resolveAttachEvidenceContext({
  input,
  redraw,
  rootDir,
  reportPath,
  stagingIndex,
}) {
  const staging = stagingIndex.get(resolve(reportPath));

  let productMode = staging?.productMode
    ?? productModeFromReportPath(reportPath);
  let networkOrder = staging?.networkOrder ?? [];
  let selectedMeta = staging?.selectedMeta ?? [];

  if (!productMode) {
    productMode = await screenProduct(input, redraw);

    if (productMode === BACK || productMode === MAIN_MENU) {
      return { rc: productMode };
    }
  }

  if (selectedMeta.length === 0) {
    if (networkOrder.length === 0) {
      const networks = await screenNetworks(input, redraw);

      if (networks === BACK || networks === MAIN_MENU) {
        return { rc: networks };
      }

      networkOrder = networks;
    }

    selectedMeta = await screenCombinedProductPick(
      input,
      redraw,
      rootDir,
      productMode,
      networkOrder,
    );

    if (selectedMeta === BACK || selectedMeta === MAIN_MENU) {
      return { rc: selectedMeta };
    }
  }

  return {
    productMode,
    networkOrder,
    selectedMeta,
    outputPath: reportPath,
  };
}

function evidenceOutputPath(reportPath) {
  const dir = dirname(reportPath);
  const base = basename(reportPath, '.xlsx');
  let candidate = join(dir, `${base}_증적.xlsx`);
  let suffix = 2;

  while (existsSync(candidate)) {
    candidate = join(dir, `${base}_증적-${suffix}.xlsx`);
    suffix += 1;
  }

  return candidate;
}

export async function runAttachEvidenceWizard({
  input,
  rootDir,
  redraw,
}) {
  while (true) {
    redraw?.();
    const stagingIndex = buildStagingMetaIndex(rootDir);
    const reportPaths = listResultReportFiles(rootDir);

    screenOpen(
      '증적 이미지를 첨부할 결과서를 선택하세요.',
      'report/result 폴더의 통합 결과서 xlsx 목록입니다.',
      '선택한 run xlsx 기준으로 이미지를 찾아 새 파일(_증적.xlsx)로 저장합니다. 원본은 바꾸지 않습니다.',
    );

    if (reportPaths.length === 0) {
      stdout.write(`  ${color.yellow}report/result에 첨부할 xlsx 결과서가 없습니다.${color.reset}\n`);
      navBackMain();
      await readChoice(input);
      return BACK;
    }

    reportPaths.forEach((reportPath, i) => {
      const staging = stagingIndex.get(resolve(reportPath));
      const hint = formatReportListHint(reportPath, staging);

      opt(i + 1, `${basename(reportPath)}  ${color.dim}(${hint})${color.reset}`);
    });
    navBackMain();

    const choice = await readChoice(input);

    if (choice === '0') {
      return MAIN_MENU;
    }

    if (choice === 'b') {
      return BACK;
    }

    const reportPath = reportPaths[Number(choice) - 1];

    if (!reportPath) {
      await pauseInvalid(input);
      continue;
    }

    const ctx = await resolveAttachEvidenceContext({
      input,
      redraw,
      rootDir,
      reportPath,
      stagingIndex,
    });

    if (ctx.rc === BACK) {
      continue;
    }

    if (ctx.rc === MAIN_MENU) {
      return MAIN_MENU;
    }

    const outputPath = evidenceOutputPath(ctx.outputPath);
    stdout.write(`\n${color.dim}증적 이미지 첨부 중…${color.reset}\n`);

    const progress = evidenceProgressPrinter();

    try {
      const result = await attachEvidenceToReport({
        reportPath: ctx.outputPath,
        outputPath,
        productMode: ctx.productMode,
        networkOrder: ctx.networkOrder,
        selectedMeta: ctx.selectedMeta,
        onEvidenceImage: progress.onImage,
      });

      progress.done();
      printEvidenceSummary(result.evidence);

      if (result.outputPath) {
        stdout.write(`\n${color.green}✅ 저장: ${result.outputPath}${color.reset}\n\n`);
      }
    } catch (error) {
      progress.done();
      stdout.write(`\n${color.red}❌ ${error?.message ?? error}${color.reset}\n\n`);
    }

    await input.question('[Enter] 계속');

    return null;
  }
}

