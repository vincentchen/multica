package dbstartup

import "testing"

func TestDescribeTarget(t *testing.T) {
	tests := []struct {
		name string
		dsn  string
		want string
	}{
		{
			name: "explicit port keeps credentials out",
			dsn:  "postgres://multica:secret@127.0.0.1:54329/multica?sslmode=disable",
			want: "127.0.0.1:54329/multica",
		},
		{
			name: "omitted port renders the libpq default",
			dsn:  "postgres://multica@localhost/multica",
			want: "localhost:5432/multica",
		},
		{
			name: "unix socket style host",
			dsn:  "postgres:///multica?host=/var/run/postgresql",
			want: "(unparseable DATABASE_URL)",
		},
		{
			name: "missing database name",
			dsn:  "postgres://multica@db.internal:6543",
			want: "db.internal:6543/(default)",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := DescribeTarget(tt.dsn); got != tt.want {
				t.Fatalf("DescribeTarget(%q) = %q, want %q", tt.dsn, got, tt.want)
			}
		})
	}
}
