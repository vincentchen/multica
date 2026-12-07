package dbstartup

import "net/url"

// DescribeTarget renders the database a DSN points at as host[:port]/database,
// with credentials removed. Startup logs use it so an operator can tell at a
// glance which PostgreSQL instance a process actually connected to — a server
// and a migration run pointed at different ports is otherwise indistinguishable
// from a schema that was never migrated.
//
// The port is always explicit: libpq silently defaults to 5432, and printing
// the default makes that assumption visible instead of implied.
func DescribeTarget(databaseURL string) string {
	u, err := url.Parse(databaseURL)
	if err != nil || u.Host == "" {
		return "(unparseable DATABASE_URL)"
	}
	host := u.Hostname()
	port := u.Port()
	if port == "" {
		port = "5432"
	}
	name := u.Path
	if len(name) > 0 && name[0] == '/' {
		name = name[1:]
	}
	if name == "" {
		name = "(default)"
	}
	return host + ":" + port + "/" + name
}
