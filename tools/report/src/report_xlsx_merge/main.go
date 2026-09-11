// report_xlsx_merge — 제품별 통합 결과서 XLSX → 최종 통합 결과서 XLSX
// CLI: --template --output --xlsx product=path (반복)
package main

import (
	"flag"
	"fmt"
	"os"
)

type multiProductXlsx []string

func (m *multiProductXlsx) String() string { return "" }
func (m *multiProductXlsx) Set(v string) error {
	*m = append(*m, v)
	return nil
}

func main() {
	templatePath := flag.String("template", "", "마스터 템플릿 xlsx")
	outputPath := flag.String("output", "", "저장할 최종 xlsx 경로")
	var xlsxArgs multiProductXlsx
	flag.Var(&xlsxArgs, "xlsx", "제품별 xlsx (product=path, 복수 지정)")
	flag.Parse()

	if *templatePath == "" || *outputPath == "" {
		die("필수 인자: --template --output --xlsx product=path (1회 이상)")
	}
	if len(xlsxArgs) < 1 {
		die("필수 인자: --xlsx product=path (1회 이상)")
	}
	if _, err := os.Stat(*templatePath); err != nil {
		die(fmt.Sprintf("템플릿 없음: %s", *templatePath))
	}

	seen := make(map[string]struct{})
	sources := make([]productSource, 0, len(xlsxArgs))
	for _, raw := range xlsxArgs {
		ps, err := parseProductXlsxArg(raw)
		if err != nil {
			die(err.Error())
		}
		if _, err := os.Stat(ps.path); err != nil {
			die(fmt.Sprintf("xlsx 없음: %s", ps.path))
		}
		if _, dup := seen[ps.product]; dup {
			die(fmt.Sprintf("동일 제품 xlsx 중복: %s", ps.product))
		}
		seen[ps.product] = struct{}{}
		sources = append(sources, ps)
	}

	if err := mergeWorkbooks(*templatePath, *outputPath, sources); err != nil {
		die(err.Error())
	}
}
