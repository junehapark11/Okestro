// report_xlsx_fill — merge CSV → master TC xlsx (excelize)
// CLI: --xlsx --product --csv (반복) [--keep-unmatched] [-o/--output]
// 단일 CSV: 기존과 동일 (result→M, 날짜→L, Note→O)
// 다중 CSV: Result 열 확장 + 비고 누적 + 요약 표 망별 복제
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/xuri/excelize/v2"
)

var productSheetHints = map[string][]string{
	"contrabass": {"CONTRABASS"},
	"viola":      {"VIOLA"},
	"ceph":       {"SDS+", "CEPH", "sds+"},
}

var productFilePrefix = map[string]string{
	"contrabass": "CONTRABASS",
	"viola":      "VIOLA",
	"ceph":       "SDS+",
}

var resultAllowed = map[string]struct{}{
	"PASS": {}, "FAIL": {}, "BLOCK": {}, "N/A": {},
}

const (
	colTC     = 5  // E
	colDate   = 12 // L
	colResult = 13 // M
	colNote   = 15 // O (단일 망; 다중 시 열 삽입 후 이동)
	startRow  = 5
	headerRow = 4 // "결과" / 망명

	summarySheetName  = "1. 요약"
	summaryBlockStart = 9
	summaryBlockEnd   = 14
	summaryBlockGap   = 2 // 블록 사이 빈 행
)

type multiString []string

func (m *multiString) String() string { return strings.Join(*m, ",") }
func (m *multiString) Set(v string) error {
	*m = append(*m, v)
	return nil
}

type rowData struct {
	result      string
	automation  string
	note        string
	performDate string
}

type envCSV struct {
	path string
	env  string
	rows map[string]rowData
}

type fillStats struct {
	sheet            string
	xlsxTC           int
	csvTC            int
	matched          int
	clearedUnmatched int
	unmatchedCSV     []string
	unmatchedXLSX    []string
	missingDate      int
	pass, fail       int
	block, na        int
	envs             []string
	multi            bool
}

func die(msg string) {
	fmt.Fprintf(os.Stderr, "❌ %s\n", msg)
	os.Exit(1)
}

func colName(n int) string {
	name, err := excelize.ColumnNumberToName(n)
	if err != nil {
		return ""
	}
	return name
}

func envSlugFromCSV(product, path string) string {
	prefix := productFilePrefix[product]
	base := filepath.Base(path)
	needle := prefix + "_통합테스트결과_"
	if !strings.HasPrefix(base, needle) {
		// 느슨 매칭: 첫 '_' 이후 패턴
		idx := strings.Index(base, "_통합테스트결과_")
		if idx < 0 {
			return strings.TrimSuffix(strings.TrimSuffix(base, ".csv"), ".CSV")
		}
		rest := base[idx+len("_통합테스트결과_"):]
		rest = strings.TrimSuffix(strings.TrimSuffix(rest, ".csv"), ".CSV")
		return rest
	}
	rest := strings.TrimPrefix(base, needle)
	rest = strings.TrimSuffix(strings.TrimSuffix(rest, ".csv"), ".CSV")
	return rest
}

// 사용자 표시용 환경명 (파일명 slug A_환경 → A 환경). Excel 기입용 slug는 변경하지 않음.
func envDisplayName(slug string) string {
	return strings.ReplaceAll(slug, "_", " ")
}

func findProductSheet(f *excelize.File, product string) (string, error) {
	hints, ok := productSheetHints[product]
	if !ok {
		return "", fmt.Errorf("알 수 없는 product: %s", product)
	}
	for _, name := range f.GetSheetList() {
		u := strings.ToUpper(name)
		for _, h := range hints {
			if strings.Contains(u, strings.ToUpper(h)) {
				return name, nil
			}
		}
	}
	return "", fmt.Errorf("제품 시트를 찾지 못함 (product=%s). sheets=%v", product, f.GetSheetList())
}

func setCell(f *excelize.File, sheet string, col, row int, val string) error {
	axis := fmt.Sprintf("%s%d", colName(col), row)
	if val == "" {
		return f.SetCellValue(sheet, axis, nil)
	}
	return f.SetCellStr(sheet, axis, val)
}

func copyCellStyle(f *excelize.File, sheet string, srcCol, dstCol, row int) {
	src := fmt.Sprintf("%s%d", colName(srcCol), row)
	dst := fmt.Sprintf("%s%d", colName(dstCol), row)
	sid, err := f.GetCellStyle(sheet, src)
	if err != nil || sid == 0 {
		return
	}
	_ = f.SetCellStyle(sheet, dst, dst, sid)
}

func mergeEnvNotes(envs []envCSV, tc string) string {
	var parts []string
	for _, e := range envs {
		d, ok := e.rows[tc]
		if !ok || strings.TrimSpace(d.note) == "" {
			continue
		}
		parts = append(parts, fmt.Sprintf("[%s]\n%s", e.env, d.note))
	}
	return strings.Join(parts, "\n\n")
}

func pickDate(envs []envCSV, tc string) string {
	for _, e := range envs {
		if d, ok := e.rows[tc]; ok && d.performDate != "" {
			return d.performDate
		}
	}
	return ""
}

// cloneResultColumnVerticalMerges: M열(colResult) 세로 병합을 추가 Result 열에 동일 행 범위로 복제.
// 단일 셀·가로 병합·다른 열 병합은 무시. 이미 존재하는 범위는 MergeCell을 건너뛴다.
func cloneResultColumnVerticalMerges(f *excelize.File, sheet string, envCount int) error {
	if envCount <= 1 {
		return nil
	}
	merges, err := f.GetMergeCells(sheet)
	if err != nil {
		return err
	}
	existing := make(map[string]struct{}, len(merges))
	type vMerge struct{ startRow, endRow int }
	var mColVertical []vMerge
	for _, m := range merges {
		start := m.GetStartAxis()
		end := m.GetEndAxis()
		sc, sr, err1 := excelize.CellNameToCoordinates(start)
		ec, er, err2 := excelize.CellNameToCoordinates(end)
		if err1 != nil || err2 != nil {
			continue
		}
		key := start + ":" + end
		existing[key] = struct{}{}
		// M열만, 세로 병합만 (시작열=종료열=M, 시작행≠종료행)
		if sc != colResult || ec != colResult || sr == er {
			continue
		}
		mColVertical = append(mColVertical, vMerge{startRow: sr, endRow: er})
	}
	for _, vm := range mColVertical {
		for i := 1; i < envCount; i++ {
			c := colResult + i
			ns := fmt.Sprintf("%s%d", colName(c), vm.startRow)
			ne := fmt.Sprintf("%s%d", colName(c), vm.endRow)
			key := ns + ":" + ne
			if _, ok := existing[key]; ok {
				continue
			}
			if err := f.MergeCell(sheet, ns, ne); err != nil {
				return fmt.Errorf("Result 열 병합 복제 실패 (%s:%s): %w", ns, ne, err)
			}
			existing[key] = struct{}{}
		}
	}
	return nil
}

// copyResultConditionalFormats copies rules scoped to the original result
// column onto each inserted result column. InsertCols only shifts ranges that
// move right, so an M-only rule stays on M.
func copyResultConditionalFormats(f *excelize.File, sheet string, envCount int) error {
	if envCount <= 1 {
		return nil
	}
	formats, err := f.GetConditionalFormats(sheet)
	if err != nil {
		return err
	}
	srcName := colName(colResult)
	type copied struct {
		refs []string
		opts []excelize.ConditionalFormatOptions
	}
	var rules []copied
	for sqref, opts := range formats {
		if len(opts) == 0 {
			continue
		}
		var refs []string
		for _, part := range strings.Fields(strings.ReplaceAll(sqref, ",", " ")) {
			if ref, ok := resultColumnRef(part); ok {
				refs = append(refs, ref)
			}
		}
		if len(refs) == 0 {
			continue
		}
		rules = append(rules, copied{refs: refs, opts: opts})
	}
	for i := 1; i < envCount; i++ {
		dstName := colName(colResult + i)
		for _, rule := range rules {
			shifted := make([]string, len(rule.refs))
			for j, ref := range rule.refs {
				shifted[j] = strings.ReplaceAll(ref, srcName, dstName)
			}
			opts := make([]excelize.ConditionalFormatOptions, len(rule.opts))
			for j, opt := range rule.opts {
				opts[j] = opt
				if opt.Type == "formula" && opt.Criteria != "" {
					opts[j].Criteria = shiftFormulaColumn(opt.Criteria, srcName, dstName)
				}
			}
			if err := f.SetConditionalFormat(sheet, strings.Join(shifted, " "), opts); err != nil {
				return fmt.Errorf("조건부 서식 복사 실패 (%s): %w", dstName, err)
			}
		}
	}
	return nil
}

func resultColumnRef(ref string) (string, bool) {
	ref = strings.ReplaceAll(ref, "$", "")
	parts := strings.Split(ref, ":")
	switch len(parts) {
	case 1:
		c, r, err := excelize.CellNameToCoordinates(parts[0])
		if err != nil || c != colResult {
			return "", false
		}
		return fmt.Sprintf("%s%d", colName(colResult), r), true
	case 2:
		c1, r1, err1 := excelize.CellNameToCoordinates(parts[0])
		c2, r2, err2 := excelize.CellNameToCoordinates(parts[1])
		if err1 != nil || err2 != nil || c1 != colResult || c2 != colResult {
			return "", false
		}
		if r1 > r2 {
			r1, r2 = r2, r1
		}
		name := colName(colResult)
		return fmt.Sprintf("%s%d:%s%d", name, r1, name, r2), true
	default:
		return "", false
	}
}

func shiftFormulaColumn(formula, srcCol, dstCol string) string {
	re := regexp.MustCompile(`(^|[^A-Za-z])(\$?)` + regexp.QuoteMeta(srcCol) + `(\$?[0-9]+)`)
	return re.ReplaceAllString(formula, "${1}${2}"+dstCol+"${3}")
}

// expandResultColumns: M 다음에 (n-1)열 삽입. M=첫 망, 이후 추가 망 Result.
// 단일 망이어도 M4 헤더는 템플릿 "결과" → 망 이름(예: 내부망)으로 교체한다.
func expandResultColumns(f *excelize.File, sheet string, envNames []string) (noteCol int, err error) {
	n := len(envNames)
	noteCol = colNote
	if n >= 1 {
		if err := setCell(f, sheet, colResult, headerRow, envNames[0]); err != nil {
			return 0, err
		}
	}
	if n <= 1 {
		return noteCol, nil
	}
	extra := n - 1
	if err := f.InsertCols(sheet, colName(colResult+1), extra); err != nil {
		return 0, fmt.Errorf("Result 열 삽입 실패: %w", err)
	}
	noteCol = colNote + extra

	w, _ := f.GetColWidth(sheet, colName(colResult))
	if w <= 0 {
		w = 9.0
	}
	for i := 0; i < n; i++ {
		c := colResult + i
		_ = f.SetColWidth(sheet, colName(c), colName(c), w)
		_ = setCell(f, sheet, c, headerRow, envNames[i])
		copyCellStyle(f, sheet, colResult, c, headerRow)
		// 헤더 위 병합 영역 행(3) 스타일도 맞춤
		copyCellStyle(f, sheet, colResult, c, 3)
	}

	// 데이터 행 스타일: 기존 M(삽입 후에도 13) 기준으로 새 열에 복사
	tcIndex, err := buildTCRowIndex(f, sheet)
	if err != nil {
		return 0, err
	}
	for _, row := range tcIndex {
		for i := 1; i < n; i++ {
			copyCellStyle(f, sheet, colResult, colResult+i, row)
		}
	}

	// M열 세로 병합 → 추가 Result 열에 동일 행 범위로 복제
	if err := cloneResultColumnVerticalMerges(f, sheet, n); err != nil {
		return 0, err
	}
	if err := copyResultConditionalFormats(f, sheet, n); err != nil {
		return 0, err
	}
	return noteCol, nil
}

func fillSheetMulti(f *excelize.File, sheet string, envs []envCSV, noteCol int, clearUnmatched bool) (*fillStats, error) {
	tcIndex, err := buildTCRowIndex(f, sheet)
	if err != nil {
		return nil, err
	}
	st := &fillStats{
		sheet:  sheet,
		xlsxTC: len(tcIndex),
		multi:  len(envs) > 1,
	}
	for _, e := range envs {
		st.envs = append(st.envs, e.env)
		st.csvTC += len(e.rows)
	}

	inAny := map[string]bool{}
	for _, e := range envs {
		for tc := range e.rows {
			inAny[tc] = true
		}
	}

	for tc, row := range tcIndex {
		if inAny[tc] {
			continue
		}
		st.unmatchedXLSX = append(st.unmatchedXLSX, tc)
		if clearUnmatched {
			_ = setCell(f, sheet, colDate, row, "")
			for i := range envs {
				_ = setCell(f, sheet, colResult+i, row, "")
			}
			_ = setCell(f, sheet, noteCol, row, "")
			st.clearedUnmatched++
		}
	}

	unionCSV := map[string]struct{}{}
	for _, e := range envs {
		for tc := range e.rows {
			unionCSV[tc] = struct{}{}
		}
	}
	for tc := range unionCSV {
		row, ok := tcIndex[tc]
		if !ok {
			st.unmatchedCSV = append(st.unmatchedCSV, tc)
			continue
		}
		if err := setCell(f, sheet, colDate, row, pickDate(envs, tc)); err != nil {
			return nil, err
		}
		if pickDate(envs, tc) == "" {
			st.missingDate++
		}
		// 첫 망 result 기준 집계 (표시용)
		primary := ""
		for i, e := range envs {
			res := ""
			if d, ok := e.rows[tc]; ok {
				res = d.result
				if res != "" {
					if _, ok := resultAllowed[res]; !ok {
						fmt.Fprintf(os.Stderr, "⚠️ 비표준 Result 기록: [%s] %s = %s\n", envDisplayName(e.env), tc, res)
					}
				}
			}
			if err := setCell(f, sheet, colResult+i, row, res); err != nil {
				return nil, err
			}
			if i == 0 {
				primary = res
			}
		}
		note := ""
		if len(envs) == 1 {
			if d, ok := envs[0].rows[tc]; ok {
				note = d.note
			}
		} else {
			note = mergeEnvNotes(envs, tc)
		}
		if err := setCell(f, sheet, noteCol, row, note); err != nil {
			return nil, err
		}
		st.matched++
		switch primary {
		case "PASS":
			st.pass++
		case "FAIL":
			st.fail++
		case "BLOCK":
			st.block++
		case "N/A":
			st.na++
		}
	}
	return st, nil
}

// 정상 완료 시 디버그/통계 덤프는 출력하지 않음. 결과서에 영향 있는 경고만 stderr.
func printStats(st *fillStats, _ string, _ []string, _ bool) {
	if st.missingDate > 0 {
		fmt.Fprintf(os.Stderr, "⚠️  날짜 파싱 실패(L 공란): %d건\n", st.missingDate)
	}
	if len(st.unmatchedCSV) > 0 {
		fmt.Fprintf(os.Stderr, "⚠️  CSV에만 있음 (%d):\n", len(st.unmatchedCSV))
		limit := 30
		for i, tc := range st.unmatchedCSV {
			if i >= limit {
				fmt.Fprintf(os.Stderr, "      … +%d more\n", len(st.unmatchedCSV)-limit)
				break
			}
			fmt.Fprintf(os.Stderr, "      - %s\n", tc)
		}
	}
}

func main() {
	xlsxPath := flag.String("xlsx", "", "대상 xlsx (복사본). 원본 템플릿 금지.")
	product := flag.String("product", "", "contrabass | viola | ceph")
	keepUnmatched := flag.Bool("keep-unmatched", false, "CSV에 없는 시트 TC의 기존 값을 유지 (기본: 비움)")
	resolveSheet := flag.Bool("resolve-sheet", false, "대상 시트명만 출력 후 종료 (--xlsx --product)")
	output := flag.String("output", "", "다른 경로로 저장 (기본: --xlsx 덮어쓰기)")
	flag.StringVar(output, "o", "", "다른 경로로 저장 (기본: --xlsx 덮어쓰기)")
	var csvPaths multiString
	flag.Var(&csvPaths, "csv", "merge CSV (복수 지정 가능: --csv a --csv b)")
	flag.Parse()

	if *xlsxPath == "" || *product == "" {
		die("필수 인자: --xlsx --product (--csv 1회 이상 또는 --resolve-sheet)")
	}
	if _, ok := productSheetHints[*product]; !ok {
		die(fmt.Sprintf("알 수 없는 product: %s (contrabass|viola|ceph)", *product))
	}
	if _, err := os.Stat(*xlsxPath); err != nil {
		die(fmt.Sprintf("xlsx 없음: %s", *xlsxPath))
	}

	if *resolveSheet {
		f, err := excelize.OpenFile(*xlsxPath)
		if err != nil {
			die(fmt.Sprintf("xlsx 열기 실패: %v", err))
		}
		defer func() { _ = f.Close() }()
		sheet, err := findProductSheet(f, *product)
		if err != nil {
			die(err.Error())
		}
		fmt.Println(sheet)
		return
	}

	if len(csvPaths) == 0 {
		die("필수 인자: --xlsx --product --csv (1회 이상)")
	}

	envs := make([]envCSV, 0, len(csvPaths))
	for _, p := range csvPaths {
		if _, err := os.Stat(p); err != nil {
			die(fmt.Sprintf("csv 없음: %s", p))
		}
		rows, err := loadCSVResults(p)
		if err != nil {
			die(err.Error())
		}
		if len(rows) == 0 {
			die(fmt.Sprintf("CSV에서 INT-* tc_id 행을 찾지 못함: %s", p))
		}
		env := envSlugFromCSV(*product, p)
		if env == "" {
			die(fmt.Sprintf("CSV 파일명에서 망을 읽을 수 없음: %s", p))
		}
		envs = append(envs, envCSV{path: p, env: env, rows: rows})
	}

	f, err := excelize.OpenFile(*xlsxPath)
	if err != nil {
		die(fmt.Sprintf("xlsx 열기 실패: %v", err))
	}
	defer func() { _ = f.Close() }()

	sheet, err := findProductSheet(f, *product)
	if err != nil {
		die(err.Error())
	}

	envNames := make([]string, len(envs))
	for i, e := range envs {
		envNames[i] = e.env
	}
	noteCol, err := expandResultColumns(f, sheet, envNames)
	if err != nil {
		die(err.Error())
	}

	st, err := fillSheetMulti(f, sheet, envs, noteCol, !*keepUnmatched)
	if err != nil {
		die(err.Error())
	}

	if len(envs) > 1 {
		if err := applyMultiEnvSummary(f, sheet, envNames); err != nil {
			fmt.Fprintf(os.Stderr, "⚠️  요약 시트 다중 망 처리 경고: %v\n", err)
		}
	}

	out := *xlsxPath
	if *output != "" {
		out = *output
	}
	if err := prepareWorkbookForExcelRecalc(f); err != nil {
		die(fmt.Sprintf("수식 재계산 설정 실패: %v", err))
	}
	if err := f.SaveAs(out); err != nil {
		die(fmt.Sprintf("저장 실패 (Excel에서 열려 있으면 닫고 재시도): %s (%v)", out, err))
	}
	printStats(st, out, csvPaths, *keepUnmatched)
}
