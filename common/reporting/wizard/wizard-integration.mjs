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
  generateIntegrationReport,
  resolveUniqueOutputPath,
} from '../integration/build-report.mjs';
import {
  generateIntegrationPpt,
  pptProducts,
  resolvePptOutputPath,
} from '../integration/pptx/build-ppt.mjs';
import {
  reportTimestamp,
} from '../run-stamp.mjs';
import {
  MAIN_MENU,
  evidenceProgressPrinter,
  formatMB,
  printEvidenceSummary,
} from './wizard-cli.mjs';
import {
  screenCombinedProductPick,
  screenConfirm,
  screenEvidenceChoice,
  screenNetworks,
  screenProduct,
  screenReportFormat,
} from './wizard-pick.mjs';

function isExit(value) {
  return value === BACK || value === MAIN_MENU;
}

function printPptSummary(outputs) {
  for (const out of outputs) {
    const ev = out.evidence;

    stdout.write(`\n  ${color.white}${out.product.toUpperCase()}${color.reset}\n`);
    stdout.write(
      `  · TC ${out.tcCount}건 (PASS ${out.counts.PASS} / FAIL ${out.counts.FAIL} / BLOCK ${out.counts.BLOCK}), 슬라이드 ${out.slides}장\n`,
    );
    stdout.write(
      `  · 증적: TC ${ev.tcWithImages}개 / 이미지 ${ev.images}장, 추가 증적 페이지 ${ev.extraPages}장, 파일 ${formatMB(out.fileBytes)}\n`,
    );

    if (out.tcCount === 0) {
      stdout.write(`  ${color.yellow}· 선택한 run에 템플릿과 일치하는 TC가 없어 목차·증적 페이지가 비어 있습니다.${color.reset}\n`);
    }

    if (out.notInTemplateResults.length > 0) {
      stdout.write(
        `  ${color.yellow}· 템플릿에 페이지가 없는 TC ${out.notInTemplateResults.length}건은 넣지 않았습니다: ${out.notInTemplateResults.slice(0, 5).join(', ')}${out.notInTemplateResults.length > 5 ? ' …' : ''}${color.reset}\n`,
      );
    }

    if (ev.notInTemplate.length > 0) {
      stdout.write(`  ${color.yellow}· 수행 결과가 없거나 템플릿에 없는 TC 이미지는 넣지 않았습니다: ${ev.notInTemplate.slice(0, 5).join(', ')}${color.reset}\n`);
    }

    if (ev.skippedFailureOnPass.length > 0) {
      stdout.write(
        `  ${color.yellow}· PASS TC에 붙은 실패 캡처 ${ev.skippedFailureOnPass.length}장은 넣지 않았습니다(같은 spec의 다른 TC 실패 화면): ${ev.skippedFailureOnPass.slice(0, 3).join(', ')}${color.reset}\n`,
      );
    }

    if (ev.unmatchedNoTc > 0) {
      stdout.write(`  ${color.yellow}· TC ID가 없는 이미지 ${ev.unmatchedNoTc}장은 넣지 않았습니다.${color.reset}\n`);
    }

    for (const warning of ev.warnings.slice(0, 5)) {
      stdout.write(`  ${color.yellow}· ${warning}${color.reset}\n`);
    }

    stdout.write(`  ${color.green}✅ 저장: ${out.outputPath}${color.reset}\n`);
  }

  stdout.write('\n');
}

async function runPptReport({
  input,
  redraw,
  rootDir,
  productMode,
  networks,
  selectedMeta,
}) {
  const stamp = reportTimestamp();
  const outputPaths = pptProducts(productMode, selectedMeta)
    .map(product => resolvePptOutputPath(rootDir, product, stamp));

  const confirmed = await screenConfirm(
    input,
    redraw,
    {
      productMode,
      networks,
      selectedMeta,
      outputPaths,
      includeEvidenceImages: true,
      format: 'pptx',
    },
  );

  if (isExit(confirmed)) {
    return confirmed;
  }

  stdout.write(
    `\n${color.dim}PPT 증적 결과서 생성 중…${color.reset}\n`,
  );

  const progress = evidenceProgressPrinter();
  let result;

  try {
    result = await generateIntegrationPpt({
      rootDir,
      productMode,
      networkOrder: networks,
      selectedMeta,
      stamp,
      onEvidenceImage: progress.onImage,
    });
  } catch (error) {
    progress.done();
    stdout.write(`\n${color.red}❌ PPT 결과서 생성 실패: ${error?.message ?? error}${color.reset}\n\n`);
    await input.question('[Enter] 계속');
    return null;
  }

  progress.done();
  printPptSummary(result.outputs);

  await input.question('[Enter] 계속');

  return null;
}

export async function runIntegrationReportWizard({
  input,
  rootDir,
  redraw,
}) {
  const format = await screenReportFormat(input, redraw);

  if (isExit(format)) {
    return format;
  }

  const productMode = await screenProduct(input, redraw);

  if (isExit(productMode)) {
    return productMode;
  }

  let networks;
  let selectedMeta;

  while (true) {
    networks = await screenNetworks(input, redraw);

    if (isExit(networks)) {
      return networks;
    }

    selectedMeta = await screenCombinedProductPick(
      input,
      redraw,
      rootDir,
      productMode,
      networks,
    );

    if (selectedMeta === MAIN_MENU) {
      return selectedMeta;
    }

    if (selectedMeta === BACK) {
      continue;
    }

    break;
  }

  if (format === 'pptx') {
    return runPptReport({
      input,
      redraw,
      rootDir,
      productMode,
      networks,
      selectedMeta,
    });
  }

  const includeEvidenceImages = await screenEvidenceChoice(input, redraw);

  if (isExit(includeEvidenceImages)) {
    return includeEvidenceImages;
  }

  const outputPath = await resolveUniqueOutputPath(
    rootDir,
    productMode,
  );

  const confirmed = await screenConfirm(
    input,
    redraw,
    {
      productMode,
      networks,
      selectedMeta,
      outputPath,
      includeEvidenceImages,
    },
  );

  if (isExit(confirmed)) {
    return confirmed;
  }

  stdout.write(
    `\n${color.dim}통합 결과서 생성 중…${color.reset}\n`,
  );

  const progress = evidenceProgressPrinter();
  const result = await generateIntegrationReport({
    rootDir,
    outputPath,
    productMode,
    networkOrder: networks,
    selectedMeta,
    includeEvidenceImages,
    onEvidenceImage: progress.onImage,
  });

  progress.done();

  if (includeEvidenceImages) {
    printEvidenceSummary(result.evidence);
  }

  stdout.write(
    `\n${color.green}✅ 저장: ${result.outputPath}${color.reset}\n\n`,
  );

  await input.question('[Enter] 계속');

  return null;
}
