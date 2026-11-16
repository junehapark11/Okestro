// 통합 결과서(PPT, 증적) 생성 — 제품별 1개, 망이 2개 이상이면 망마다 1개
// 외부 프로그램·npm 모듈 없이 Node 내장 모듈만 사용 (별도 설치 없이 동작)
import {
  mkdir,
  readFile,
} from 'node:fs/promises';
import {
  basename,
  dirname,
  join,
} from 'node:path';

import {
  buildProductMergeModel,
} from '../build-report.mjs';
import {
  PPT_OUTPUT_BASENAME,
  PPT_TEMPLATE_REL,
  RESULT_DIR_REL,
} from '../constants.mjs';
import {
  collectEvidenceImages,
} from '../evidence-images.mjs';
import {
  networksMatch,
} from '../run-sources.mjs';
import {
  sanitizeReportNameSegment,
} from '../../report-names.mjs';
import {
  shrinkEvidenceImage,
} from '../image_xlsx/resize.mjs';
import {
  reportTimestamp,
} from '../../run-stamp.mjs';
import {
  layoutEvidencePages,
} from './evidence-layout.mjs';
import {
  PptxPackage,
} from './package.mjs';
import {
  appendShapes,
  cellAfterLabel,
  findShape,
  gridColumns,
  hasShape,
  nextShapeId,
  pictureXml,
  removeShape,
  replaceShape,
  setBodyText,
  setCellAfterLabel,
  setCellMatching,
  setShapeText,
  shapeFrame,
  tableCells,
  tableRows,
  textBoxXml,
} from './slide-xml.mjs';

const SHAPE = {
  summaryCount: 'scenario-count',
  summaryTable: 'execution-summary',
  verification: 'verification-metadata',
  list: 'scenario-contents',
  caseMeta: 'case-metadata',
  evidence: 'evidence-and-steps',
  pageNumber: 'page-number',
};

const IMAGE_MAX_WIDTH = 1600;

const RESULT_COLOR = {
  FAIL: 'D93025',
  BLOCK: 'E37400',
  'N/A': '808080',
};

/** 결과서 xlsx 값(PASS | FAIL | BLOCK | N/A) → PPT 표기 */
export function toPptResult(templateResult) {
  if (templateResult === 'PASS') {
    return 'PASS';
  }

  if (templateResult === 'FAIL') {
    return 'FAIL';
  }

  if (templateResult === 'BLOCK') {
    return 'BLOCK';
  }

  if (templateResult === 'N/A') {
    return 'N/A';
  }

  return 'BLOCK';
}

const RESULT_PRIORITY = {
  FAIL: 4,
  PASS: 3,
  BLOCK: 2,
  'N/A': 1,
};

/**
 * 망별 병합 모델 → TC별 단일 결과 (망이 여러 개면 FAIL > PASS > BLOCK)
 * @returns {Map<string, string>}
 */
export function combineResultsAcrossEnvs(model) {
  const out = new Map();

  for (const env of model.envs) {
    for (const [tc, row] of Object.entries(env.rows)) {
      const result = toPptResult(row.result);
      const prev = out.get(tc);

      if (!prev || RESULT_PRIORITY[result] > RESULT_PRIORITY[prev]) {
        out.set(tc, result);
      }
    }
  }

  return out;
}

export function countResults(results) {
  const counts = {
    PASS: 0,
    FAIL: 0,
    BLOCK: 0,
    'N/A': 0,
  };

  for (const result of results.values()) {
    if (result in counts) {
      counts[result] += 1;
    } else {
      counts.BLOCK += 1;
    }
  }

  return counts;
}

function performDateRange(model) {
  const dates = model.envs
    .flatMap(env => Object.values(env.rows).map(r => r.performDate))
    .filter(Boolean)
    .sort();

  if (dates.length === 0) {
    return '';
  }

  return dates[0] === dates.at(-1) ? dates[0] : `${dates[0]} ~ ${dates.at(-1)}`;
}

export function resolvePptOutputPath(
  rootDir,
  product,
  stamp = reportTimestamp(),
  network,
) {
  const base = PPT_OUTPUT_BASENAME[product];
  const net = network
    ? `${sanitizeReportNameSegment(network)}-`
    : '';

  return join(rootDir, RESULT_DIR_REL, `${base}-${net}${stamp}.pptx`);
}

/**
 * 생성할 PPT 파일 단위 — 망이 2개 이상이면 제품×망, 아니면 제품만
 * @returns {{ product: string, network?: string }[]}
 */
export function pptGenerationJobs(productMode, selectedMeta, networkOrder) {
  const products = pptProducts(productMode, selectedMeta);

  if (networkOrder.length <= 1) {
    return products.map(product => ({ product }));
  }

  return products.flatMap(product => (
    networkOrder.map(network => ({ product, network }))
  ));
}

// --- 슬라이드 분류 ---

function classify(slide) {
  if (hasShape(slide.xml, SHAPE.summaryTable)) {
    return 'summary';
  }

  if (hasShape(slide.xml, SHAPE.list)) {
    return 'list';
  }

  if (hasShape(slide.xml, SHAPE.evidence)) {
    return 'tc';
  }

  return 'other';
}

// --- 2페이지: 검증 정보 · 집계 ---

function fillSummarySlide(slide, { counts, total, networks, dateRange }) {
  let { xml } = slide;

  xml = setCellAfterLabel(xml, '시나리오 수', `${total}건`);
  xml = setCellAfterLabel(xml, 'PASS', String(counts.PASS));
  xml = setCellAfterLabel(xml, 'FAIL', String(counts.FAIL));
  xml = setCellAfterLabel(xml, 'BLOCK', String(counts.BLOCK));
  xml = setCellAfterLabel(xml, 'N/A', String(counts['N/A']));

  if (networks.length > 0 && cellAfterLabel(xml, '검증 환경') === '기입') {
    xml = setCellAfterLabel(xml, '검증 환경', networks.join(', '));
  }

  if (dateRange && cellAfterLabel(xml, '검증 일정') === '기입') {
    xml = setCellAfterLabel(xml, '검증 일정', dateRange);
  }

  slide.xml = xml;
}

// --- 3페이지~: 시나리오 목차 (수행한 TC만 앞에서부터 다시 채움) ---

function readListRows(slide) {
  const frame = findShape(slide.xml, SHAPE.list);
  const rows = tableRows(frame.xml);

  return {
    frame,
    header: rows[0],
    rows: rows.slice(1).map(row => ({
      ...row,
      tcId: tableCells(row.xml)[0]?.text ?? '',
    })),
  };
}

function setRowResult(rowXml, result) {
  const cells = tableCells(rowXml);
  const cell = cells[2];

  if (!cell) {
    return rowXml;
  }

  return rowXml.slice(0, cell.start)
    + setBodyText(cell.xml, result, { color: RESULT_COLOR[result] })
    + rowXml.slice(cell.end);
}

function writeListSlide(slide, parsed, rows) {
  const { frame, header } = parsed;
  const allRows = tableRows(frame.xml);
  const height = header.height + rows.reduce((n, r) => n + r.height, 0);
  let frameXml = frame.xml.slice(0, allRows[0].start)
    + header.xml
    + rows.map(r => r.xml).join('')
    + frame.xml.slice(allRows.at(-1).end);

  frameXml = frameXml.replace(/(<a:ext\s+cx="\d+"\s+cy=")\d+(")/, `$1${height}$2`);
  slide.xml = replaceShape(slide.xml, findShape(slide.xml, SHAPE.list), frameXml);
}

function fillListSlides(pkg, listSlides, results) {
  const parsed = listSlides.map(readListRows);
  const executed = parsed
    .flatMap(p => p.rows)
    .filter(row => results.has(row.tcId))
    .map(row => {
      const xml = setRowResult(row.xml, results.get(row.tcId));
      return {
        ...row,
        xml,
      };
    });

  // 템플릿 페이지별 행 수 중 가장 작은 값(마지막 페이지 제외)을 한 페이지 용량으로 사용
  const capacities = parsed.map(p => p.rows.length);
  const capacity = Math.max(1, Math.min(...(capacities.length > 1 ? capacities.slice(0, -1) : capacities)));
  const pages = [];

  for (let i = 0; i < executed.length; i += capacity) {
    pages.push(executed.slice(i, i + capacity));
  }

  if (pages.length === 0) {
    pages.push([]);
  }

  let last = null;

  pages.forEach((rows, i) => {
    let slide = listSlides[i];
    let p = parsed[i];

    if (!slide) {
      slide = pkg.cloneSlide(listSlides.at(-1), last);
      p = readListRows(slide);
    }

    writeListSlide(slide, p, rows);
    last = slide;
  });

  for (const slide of listSlides.slice(pages.length)) {
    pkg.removeSlide(slide);
  }

  return new Set(executed.map(r => r.tcId));
}

// --- 6페이지~: TC별 증적 ---

function tcGeometry(xml) {
  const frame = findShape(xml, SHAPE.evidence);
  const box = shapeFrame(frame.xml);
  const rows = tableRows(frame.xml);
  const headerH = rows[0]?.height ?? 0;
  const firstCol = gridColumns(frame.xml)[0] ?? box.w / 2;

  return {
    cell: {
      x: box.x,
      y: box.y + headerH,
      w: firstCol,
      h: box.h - headerH,
    },
    body: {
      x: box.x,
      y: box.y + headerH,
      w: box.w,
      h: box.h - headerH,
    },
    header: {
      x: box.x,
      y: box.y,
      w: box.w,
      h: headerH,
    },
  };
}

function captionText(image, showEnv) {
  const name = image.name.replace(/\.(png|jpe?g)$/i, '');
  return showEnv && image.env ? `${name} · ${image.env}` : name;
}

function placeImages(pkg, slide, items, showEnv) {
  let id = nextShapeId(slide.xml);
  const shapes = [];

  for (const item of items) {
    const rid = pkg.addImage(slide, item.image.buffer, item.image.extension);

    shapes.push(pictureXml({
      id: id++,
      name: `evidence-image-${id}`,
      descr: item.image.name,
      rid,
      x: item.x,
      y: item.y,
      cx: item.cx,
      cy: item.cy,
    }));

    if (item.caption) {
      shapes.push(textBoxXml({
        id: id++,
        name: `evidence-caption-${id}`,
        text: captionText(item.image, showEnv),
        x: item.caption.x,
        y: item.caption.y,
        cx: item.caption.cx,
        cy: item.caption.cy,
      }));
    }
  }

  slide.xml = appendShapes(slide.xml, shapes.join(''));
}

/** 증적 전용 페이지: 상단 메타 표는 두고, 시나리오·예상 결과 표 자리를 이미지 영역으로 사용 */
function toEvidenceOnlySlide(slide, geometry, label) {
  const headerFrame = findShape(slide.xml, SHAPE.evidence);
  const headerXml = textBoxXml({
    id: nextShapeId(slide.xml),
    name: 'evidence-continued-label',
    text: label,
    x: geometry.header.x,
    y: geometry.header.y,
    cx: geometry.header.w,
    cy: geometry.header.h,
    size: 1000,
    color: '202124',
    align: 'l',
    bold: true,
  });

  slide.xml = headerFrame ? removeShape(slide.xml, SHAPE.evidence) : slide.xml;
  slide.xml = appendShapes(slide.xml, headerXml);
}

async function loadImage(image, stats) {
  const original = await readFile(image.path);
  const shrunk = shrinkEvidenceImage(original, { maxWidth: IMAGE_MAX_WIDTH });

  stats.originalBytes += original.length;
  stats.finalBytes += shrunk.buffer.length;

  if (shrunk.resized) {
    stats.resized += 1;
  }

  if (shrunk.warning) {
    stats.warnings.push(`${image.name}: ${shrunk.warning}`);
  }

  return {
    ...image,
    buffer: shrunk.buffer,
    width: shrunk.width,
    height: shrunk.height,
    extension: shrunk.extension,
  };
}

async function fillTcSlides(pkg, tcSlides, {
  results,
  imagesByTc,
  showEnv,
  stats,
  onEvidenceImage,
}) {
  for (const slide of tcSlides) {
    const tcId = cellAfterLabel(slide.xml, 'TC_ID');
    const result = results.get(tcId);

    if (!result) {
      pkg.removeSlide(slide);
      continue;
    }

    slide.xml = setCellAfterLabel(slide.xml, '결과', result, { color: RESULT_COLOR[result] });

    const images = [];

    for (const image of imagesByTc.get(tcId) ?? []) {
      images.push(await loadImage(image, stats));
      onEvidenceImage?.(image);
    }

    stats.images += images.length;
    stats.tcWithImages += images.length > 0 ? 1 : 0;
    imagesByTc.delete(tcId);

    const geometry = tcGeometry(slide.xml);
    const pages = layoutEvidencePages(images, geometry);
    const total = pages.length;

    slide.xml = setCellMatching(slide.xml, /^Playwright/, images.length > 0 ? '' : '증적 이미지 없음');

    if (total > 1) {
      slide.xml = setCellMatching(slide.xml, '증적', `증적 (1/${total})`);
    }

    // 이미지를 넣기 전에 복제해야 이미지 관계가 섞이지 않음
    const pageSlides = [slide];

    for (let i = 1; i < total; i += 1) {
      pageSlides.push(pkg.cloneSlide(slide, pageSlides.at(-1)));
    }

    pages.forEach((page, i) => {
      const target = pageSlides[i];

      if (i > 0) {
        if (page.kind === 'evidence') {
          toEvidenceOnlySlide(target, geometry, `증적 (${i + 1}/${total})`);
        } else {
          target.xml = setCellMatching(target.xml, /^증적 \(\d+\/\d+\)$/, `증적 (${i + 1}/${total})`);
        }
      }

      placeImages(pkg, target, page.items, showEnv);
    });

    stats.extraPages += total - 1;
  }

  // 템플릿에 페이지가 없는 TC의 이미지
  for (const [tcId, list] of imagesByTc) {
    stats.notInTemplate.push(`${tcId} (${list.length}장)`);
  }
}

function renumberPages(pkg) {
  const total = pkg.slides.length;

  pkg.slides.forEach((slide, i) => {
    if (hasShape(slide.xml, SHAPE.pageNumber)) {
      slide.xml = setShapeText(slide.xml, SHAPE.pageNumber, `${i + 1} / ${total}`);
    }
  });
}

/** 제품·망별 수집 이미지 → TC별 하나의 목록 (망 순서 → 촬영 순서) */
function imagesByTcForProduct(collected, networks) {
  const byTc = new Map();
  let unmatchedNoTc = 0;

  for (const env of collected?.envs ?? []) {
    if (!networks.includes(env.env)) {
      continue;
    }

    unmatchedNoTc += env.unmatched.length;

    for (const [tc, list] of env.byTc) {
      if (!byTc.has(tc)) {
        byTc.set(tc, []);
      }

      byTc.get(tc).push(...list.map(image => ({
        ...image,
        env: env.env,
      })));
    }
  }

  return {
    byTc,
    unmatchedNoTc,
  };
}

export async function buildProductPpt({
  rootDir,
  product,
  networkOrder,
  selectedMeta,
  outputPath,
  onEvidenceImage,
  networkScope,
}) {
  const effectiveOrder = networkScope ? [networkScope] : networkOrder;
  const metaForProduct = selectedMeta.filter(m => (
    m.product === product
    && effectiveOrder.some(n => networksMatch(n, m.network))
  ));
  const model = await buildProductMergeModel(metaForProduct, effectiveOrder);
  const results = combineResultsAcrossEnvs(model);
  const networks = model.envs
    .filter(env => Object.keys(env.rows).length > 0)
    .map(env => env.env);

  const pkg = await PptxPackage.open(join(rootDir, PPT_TEMPLATE_REL[product]));
  const byKind = {
    summary: [],
    list: [],
    tc: [],
  };

  for (const slide of pkg.slides) {
    byKind[classify(slide)]?.push(slide);
  }

  // 템플릿에 페이지가 있는 TC만 결과서에 넣음 (엑셀 결과서와 같은 기준)
  const templateTcs = new Set(byKind.tc.map(s => cellAfterLabel(s.xml, 'TC_ID')));
  const notInTemplateResults = [...results.keys()].filter(tc => !templateTcs.has(tc));

  for (const tc of notInTemplateResults) {
    results.delete(tc);
  }

  const counts = countResults(results);

  for (const slide of byKind.summary) {
    fillSummarySlide(slide, {
      counts,
      total: results.size,
      networks,
      dateRange: performDateRange(model),
    });
  }

  if (byKind.list.length > 0) {
    fillListSlides(pkg, byKind.list, results);
  }

  const { byTc, unmatchedNoTc } = imagesByTcForProduct(
    collectEvidenceImages({
      selectedMeta: metaForProduct,
      networkOrder: effectiveOrder,
    }).get(product),
    effectiveOrder,
  );

  const stats = {
    images: 0,
    tcWithImages: 0,
    extraPages: 0,
    resized: 0,
    originalBytes: 0,
    finalBytes: 0,
    warnings: [],
    notInTemplate: [],
    unmatchedNoTc,
  };

  await fillTcSlides(pkg, byKind.tc, {
    results,
    imagesByTc: byTc,
    showEnv: !networkScope && networks.length > 1,
    stats,
    onEvidenceImage,
  });

  renumberPages(pkg);

  await mkdir(dirname(outputPath), { recursive: true });
  const fileBytes = await pkg.save(outputPath);

  return {
    product,
    outputPath,
    outputName: basename(outputPath),
    slides: pkg.slides.length,
    tcCount: results.size,
    counts,
    networks,
    notInTemplateResults,
    fileBytes,
    evidence: stats,
  };
}

/** 생성 대상 제품 — selectedMeta를 주면 선택한 run이 있는 제품만 (빈 결과서는 만들지 않음) */
export function pptProducts(productMode, selectedMeta) {
  const products = productMode === 'both'
    ? ['contrabass', 'viola']
    : [productMode];

  if (!selectedMeta) {
    return products;
  }

  return products.filter(product => selectedMeta.some(m => m.product === product));
}

/** 제품 하나면 1개, 두 제품이면 제품별로 1개씩 생성 */
export async function generateIntegrationPpt({
  rootDir,
  productMode,
  networkOrder,
  selectedMeta,
  onEvidenceImage,
  stamp = reportTimestamp(),
}) {
  const jobs = pptGenerationJobs(productMode, selectedMeta, networkOrder);
  const outputs = [];

  for (const { product, network } of jobs) {
    outputs.push(await buildProductPpt({
      rootDir,
      product,
      networkOrder,
      selectedMeta,
      networkScope: network,
      outputPath: resolvePptOutputPath(rootDir, product, stamp, network),
      onEvidenceImage,
    }));
  }

  return { outputs };
}
