package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLoadCSVResultsUsesEnvironmentColumn(t *testing.T) {
	tests := []struct {
		name    string
		content string
		wantEnv string
		wantErr string
	}{
		{
			name:    "decomposed filename",
			content: "tc_id,result,environment\nINT-CON-001,PASS,내부망\n",
			wantEnv: "내부망",
		},
		{
			name:    "mixed environments",
			content: "tc_id,result,environment\nINT-CON-001,PASS,내부망\nINT-CON-002,FAIL,외부망\n",
			wantErr: "서로 다른 environment",
		},
		{
			name:    "missing environment",
			content: "tc_id,result,environment\nINT-CON-001,PASS,\n",
			wantErr: "environment 값 없음",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "CONTRABASS_통합테스트결과_내부망.csv")
			if err := os.WriteFile(path, []byte(tt.content), 0600); err != nil {
				t.Fatal(err)
			}
			rows, env, err := loadCSVResults(path)
			if tt.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
					t.Fatalf("error = %v, want %q", err, tt.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if env != tt.wantEnv || len(rows) != 1 {
				t.Fatalf("environment = %q, rows = %d", env, len(rows))
			}
		})
	}
}
