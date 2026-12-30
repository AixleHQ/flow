package relay

import (
	"net/http"
	"strconv"
)

// refusalBody is a refusal's JSON body. Runners below 0.8.0 read a code only from exactly
// `error` and `message` (PROTOCOL.md §3).
func refusalBody(r *http.Request, code, message string) map[string]string {
	key := "error"
	if readsRefusalCode(r.Header.Get(versionHeader)) {
		key = "code"
	}
	return map[string]string{key: code, "message": message}
}

func readsRefusalCode(version string) bool {
	m := semver.FindStringSubmatch(version)
	if m == nil {
		return false
	}
	// The error is ignored: on overflow ParseUint returns the maximum, which compares right.
	major, _ := strconv.ParseUint(m[1], 10, 64)
	minor, _ := strconv.ParseUint(m[2], 10, 64)
	patch, _ := strconv.ParseUint(m[3], 10, 64)
	return major > 0 || minor > 8 || minor == 8 && (patch > 0 || m[4] == "")
}
