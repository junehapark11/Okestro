package main

import (
	"strings"
	"testing"

	"github.com/xuri/excelize/v2"
)

func TestCopyResultConditionalFormats(t *testing.T) {
	f := excelize.NewFile()
	sheet := "Sheet1"
	style, err := f.NewConditionalStyle(&excelize.Style{
		Font: &excelize.Font{Color: "9A0511"},
		Fill: excelize.Fill{Type: "pattern", Color: []string{"FEC7CE"}, Pattern: 1},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := f.SetConditionalFormat(sheet, "M5:M20", []excelize.ConditionalFormatOptions{
		{Type: "cell", Criteria: "==", Value: "\"FAIL\"", Format: &style},
		{Type: "formula", Criteria: `AND(M5="PASS",L5<>"")`, Format: &style},
	}); err != nil {
		t.Fatal(err)
	}

	if err := copyResultConditionalFormats(f, sheet, 3); err != nil {
		t.Fatal(err)
	}

	formats, err := f.GetConditionalFormats(sheet)
	if err != nil {
		t.Fatal(err)
	}
	var sawN, sawO bool
	for sqref, opts := range formats {
		if strings.Contains(sqref, "N5:N20") {
			sawN = true
			assertCopiedRule(t, opts, "N")
		}
		if strings.Contains(sqref, "O5:O20") {
			sawO = true
			assertCopiedRule(t, opts, "O")
		}
		if strings.Contains(sqref, "M5:M20") {
			assertCopiedRule(t, opts, "M")
		}
	}
	if !sawN || !sawO {
		t.Fatalf("copied ranges missing: %+v", formats)
	}
}

func assertCopiedRule(t *testing.T, opts []excelize.ConditionalFormatOptions, col string) {
	t.Helper()
	if len(opts) != 2 {
		t.Fatalf("%s rules = %d, want 2", col, len(opts))
	}
	if opts[0].Type != "cell" || opts[0].Value != `"FAIL"` {
		t.Fatalf("%s cell rule = %+v", col, opts[0])
	}
	want := `AND(` + col + `5="PASS",L5<>"")`
	if opts[1].Type != "formula" || opts[1].Criteria != want {
		t.Fatalf("%s formula = %q, want %q", col, opts[1].Criteria, want)
	}
}
